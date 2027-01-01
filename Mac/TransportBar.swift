import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum RailTab: String, CaseIterable {
    case upNext = "Up Next"
    case library = "Library"
    case albums = "Albums"
    case playlists = "Playlists"
}

struct RailCollectionKey: Hashable {
    let id: String
    let title: String
    let artist: String
}

func formatTrackTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    return String(format: "%d:%02d", total / 60, total % 60)
}

func formatPlaylistDuration(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "" }
    let total = Int(seconds.rounded())
    if total < 60 { return "\(total) sec" }
    let mins = total / 60
    if mins < 60 { return "\(mins) min" }
    let hrs = mins / 60
    let rem = mins % 60
    return rem == 0 ? "\(hrs) hr" : "\(hrs) hr \(rem) min"
}

private struct PlaylistAddRequest: Identifiable {
    let id = UUID()
    let title: String
    let trackIds: [String]
}

private struct PlaylistRenameRequest: Identifiable {
    let id: String
    let currentName: String
}

private struct PlaylistDeleteRequest: Identifiable {
    let id: String
    let name: String
}

private struct PlaylistIDBox: Identifiable {
    let id: String
}

// MARK: - Live Audio-Synced Acoustic Indicators

struct EqualizerBars: View {
    @ObservedObject var meter: LevelMeter
    let active: Bool
    var color: Color = champagne
    var animated: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func barFractions(bands: [Float], active: Bool, animated: Bool = true) -> [CGFloat] {
        guard active else { return [0, 0, 0] }
        let hasSignal = bands.count == 4 && (bands[0] > 0.005 || bands[1] > 0.005 || bands[2] > 0.005 || bands[3] > 0.005)
        if !animated && !hasSignal {
            return [0.54, 0.92, 0.68]
        }
        guard bands.count == 4 else { return [0, 0, 0] }
        let bass = CGFloat(max(0, min(1, bands[0])))
        let mid = CGFloat(max(0, min(1, max(bands[1], bands[2] * 0.88))))
        let treble = CGFloat(max(0, min(1, max(bands[3], bands[2] * 0.62))))
        return [bass, mid, treble]
    }

    private var barFractions: [CGFloat] {
        Self.barFractions(bands: meter.bands, active: active, animated: animated)
    }

    var body: some View {
        let levels = barFractions
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<3, id: \.self) { index in
                let fraction = levels[index]
                Capsule(style: .circular)
                    .fill(color)
                    .frame(width: 2.6, height: max(2.6, 2.6 + 11.4 * fraction))
            }
        }
        .frame(width: 14, height: 14, alignment: .bottom)
        .animation((animated && !reduceMotion) ? .linear(duration: 0.045) : nil, value: levels)
        .accessibilityHidden(true)
    }
}

struct CompactWaveformBars: View {
    @ObservedObject var meter: LevelMeter
    let active: Bool
    var animated: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Symmetric frequency mapping across 16 bars: edges = Air/Treble, mid = Presence/Low-Mid, center = Bass/Punch
    private static let bandMap: [(band: Int, weight: CGFloat)] = [
        (3, 0.42), (3, 0.68), (2, 0.56), (2, 0.82),
        (1, 0.78), (1, 0.95), (0, 0.88), (0, 1.00),
        (0, 0.96), (0, 0.84), (1, 0.92), (1, 0.72),
        (2, 0.78), (2, 0.52), (3, 0.64), (3, 0.38)
    ]

    static func barHeights(bands: [Float], rms: Float, active: Bool, animated: Bool = true) -> [CGFloat] {
        guard active else { return Array(repeating: 2.2, count: bandMap.count) }
        let hasSignal = bands.count == 4 && (bands[0] > 0.005 || bands[1] > 0.005 || bands[2] > 0.005 || bands[3] > 0.005)
        if !animated && !hasSignal {
            return bandMap.map { max(2.2, 13.0 * $0.weight * 0.68) }
        }
        guard bands.count == 4 else { return Array(repeating: 2.2, count: bandMap.count) }
        let rmsLift = CGFloat(max(0, min(1, rms))) * 0.18
        return bandMap.map { spec in
            let energy = min(1.0, CGFloat(max(0, min(1, bands[spec.band]))) + rmsLift)
            return max(2.2, 2.2 + 11.8 * spec.weight * energy)
        }
    }

    private var barHeights: [CGFloat] {
        Self.barHeights(bands: meter.bands, rms: meter.rms, active: active, animated: animated)
    }

    var body: some View {
        let heights = barHeights
        HStack(alignment: .center, spacing: 2.2) {
            ForEach(heights.indices, id: \.self) { i in
                Capsule(style: .circular)
                    .fill(active ? Color.white.opacity(0.62) : Color.white.opacity(0.24))
                    .frame(width: 1.7, height: heights[i])
            }
        }
        .frame(height: 14, alignment: .leading)
        .animation((animated && !reduceMotion) ? .linear(duration: 0.045) : nil, value: heights)
        .accessibilityHidden(true)
    }
}

// MARK: - Glowing Warm-Champagne Scrubber

struct GlassScrubber: View {
    let trackID: UUID?
    let position: Double
    let duration: Double
    let enabled: Bool
    let onSeek: (Double) -> Void

    @State private var dragValue: Double?
    @State private var dragTrackID: UUID?
    @State private var hovering = false
    @State private var pointerInteracting = false
    @State private var keyboardFocused = false
    @FocusState private var focused: Bool

    private var current: Double { dragValue ?? position }
    private var total: Double { max(duration, current, 1) }
    private var fraction: Double {
        guard enabled, total > 0 else { return 0 }
        return min(1, max(0, current / total))
    }

    private func commitSeek(_ target: Double) {
        onSeek(min(duration, max(0, target)))
    }

    private func stepSeek(_ delta: Double) {
        guard enabled, duration > 0 else { return }
        keyboardFocused = true
        commitSeek(current + delta)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(enabled ? formatTrackTime(current) : "0:00")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(silver)
                .frame(minWidth: 32, alignment: .trailing)

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let fillWidth = width * fraction
                let enlarged = hovering || dragValue != nil || keyboardFocused
                ZStack(alignment: .leading) {
                    if keyboardFocused {
                        Capsule(style: .circular)
                            .strokeBorder(champagne.opacity(0.68), lineWidth: 1.4)
                            .frame(height: 14)
                            .padding(.horizontal, -3)
                            .shadow(color: champagne.opacity(0.45), radius: 5)
                    }

                    Capsule(style: .circular)
                        .fill(Color.white.opacity(0.14))
                        .frame(height: 4)
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                        )

                    if enabled && fillWidth > 0 {
                        Capsule(style: .circular)
                            .fill(champagne.opacity(0.45))
                            .frame(width: max(4, fillWidth), height: 6)
                            .blur(radius: 4)

                        Capsule(style: .circular)
                            .fill(
                                LinearGradient(
                                    colors: [champagneDeep.opacity(0.88), champagne, ivory],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(4, fillWidth), height: 4)

                        Circle()
                            .fill(ivory)
                            .frame(width: enlarged ? 11 : 7,
                                   height: enlarged ? 11 : 7)
                            .shadow(color: champagne.opacity(0.75), radius: 5)
                            .offset(x: max(0, min(width - 7, fillWidth - (enlarged ? 5.5 : 3.5))))
                    }
                }
                .frame(height: 20)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard enabled else { return }
                            pointerInteracting = true
                            keyboardFocused = false
                            if dragTrackID == nil { dragTrackID = trackID }
                            guard dragTrackID == trackID else { return }
                            let ratio = min(1, max(0, value.location.x / width))
                            dragValue = ratio * duration
                        }
                        .onEnded { value in
                            defer {
                                dragValue = nil
                                dragTrackID = nil
                                DispatchQueue.main.async { pointerInteracting = false }
                            }
                            guard enabled, dragTrackID == trackID else { return }
                            let ratio = min(1, max(0, value.location.x / width))
                            commitSeek(ratio * duration)
                        }
                )
            }
            .frame(height: 20)
            .focusable(enabled)
            .focusEffectDisabled()
            .focused($focused)
            .onChange(of: focused) { _, isFocused in
                if isFocused {
                    if !pointerInteracting { keyboardFocused = true }
                } else {
                    keyboardFocused = false
                }
            }
            .onMoveCommand { direction in
                if direction == .left || direction == .down { stepSeek(-5) }
                if direction == .right || direction == .up { stepSeek(5) }
            }
            .onHover { hovering = $0 }
            .onChange(of: trackID) { _, _ in
                dragValue = nil
                dragTrackID = nil
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Track position")
            .accessibilityValue(enabled ? "\(formatTrackTime(current)) of \(formatTrackTime(duration))" : "No track loaded")
            .accessibilityAdjustableAction { direction in
                stepSeek(direction == .increment ? 5 : -5)
            }

            Text(enabled && duration > 0 ? formatTrackTime(duration) : "–:––")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(silver)
                .frame(minWidth: 32, alignment: .leading)
        }
        .opacity(enabled ? 1 : 0.52)
    }
}

// MARK: - Left Hero Stage (B2 Cinema Sanctuary)

struct CinemaHeroStage: View {
    @ObservedObject var model: AudioModel
    let compactStage: Bool
    let animateLive: Bool
    let aura: AlbumAura
    let onOpenSettings: () -> Void
    var onOpenArtist: ((OwnedSong) -> Void)? = nil

    @State private var artistHovered = false

    private var deck: Playback { model.deck }
    private var artSize: CGFloat { compactStage ? 182 : 216 }
    private var isPlayingLibrary: Bool { model.inLibrary && deck.state.isPlaying }
    private var hasTrack: Bool { deck.selected != nil }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)

            // Large crisp rounded-square artwork with wide, smooth multi-stop directional two-tone aura
            // Aura lives in .background so it never inflates CinemaHeroStage's layout width!
            heroArtwork
                .frame(width: artSize, height: artSize)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.28), .white.opacity(0.09), .white.opacity(0.05)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                )
                .shadow(color: aura.lowerRight.opacity(0.18), radius: 26, x: 8, y: 12)
                .shadow(color: .black.opacity(0.42), radius: 18, y: 10)
                .background {
                    ZStack {
                        // Concentrated inner directional glow wrapping artwork edges (cool upper-left, warm lower-right)
                        Circle()
                            .fill(
                                RadialGradient(
                                    stops: [
                                        .init(color: aura.upperLeft.opacity(0.36), location: 0.0),
                                        .init(color: aura.upperLeft.opacity(0.22), location: 0.32),
                                        .init(color: aura.upperLeft.opacity(0.08), location: 0.62),
                                        .init(color: .clear, location: 1.0)
                                    ],
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: artSize * 0.78
                                )
                            )
                            .frame(width: artSize * 1.56, height: artSize * 1.56)
                            .offset(x: -24, y: -18)

                        Circle()
                            .fill(
                                RadialGradient(
                                    stops: [
                                        .init(color: aura.lowerRight.opacity(0.36), location: 0.0),
                                        .init(color: aura.lowerRight.opacity(0.22), location: 0.32),
                                        .init(color: aura.lowerRight.opacity(0.08), location: 0.62),
                                        .init(color: .clear, location: 1.0)
                                    ],
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: artSize * 0.78
                                )
                            )
                            .frame(width: artSize * 1.56, height: artSize * 1.56)
                            .offset(x: 26, y: 22)

                        // Wider soft ambient atmospheric falloff
                        Circle()
                            .fill(
                                RadialGradient(
                                    stops: [
                                        .init(color: aura.upperLeft.opacity(0.18), location: 0.0),
                                        .init(color: aura.upperLeft.opacity(0.09), location: 0.36),
                                        .init(color: aura.upperLeft.opacity(0.025), location: 0.68),
                                        .init(color: .clear, location: 1.0)
                                    ],
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: artSize * 1.12
                                )
                            )
                            .frame(width: artSize * 2.24, height: artSize * 2.24)
                            .offset(x: -44, y: -32)

                        Circle()
                            .fill(
                                RadialGradient(
                                    stops: [
                                        .init(color: aura.lowerRight.opacity(0.18), location: 0.0),
                                        .init(color: aura.lowerRight.opacity(0.09), location: 0.36),
                                        .init(color: aura.lowerRight.opacity(0.025), location: 0.68),
                                        .init(color: .clear, location: 1.0)
                                    ],
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: artSize * 1.12
                                )
                            )
                            .frame(width: artSize * 2.24, height: artSize * 2.24)
                            .offset(x: 46, y: 36)
                    }
                    .allowsHitTesting(false)
                }
                .frame(height: artSize)

            // Title & Muted Format Subtitle (artist name clickable to jump to deduplicated Artist view)
            VStack(spacing: 5) {
                Text(heroTitle)
                    .font(.system(size: compactStage ? 18.5 : 21, weight: .semibold, design: .default))
                    .foregroundStyle(.white.opacity(0.96))
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)

                if let selected = deck.selected, let song = selected.song,
                   !AlbumGrouping.primaryArtist(for: song).isEmpty, let onOpenArtist {
                    let ext = song.ext.uppercased()
                    let suffix = !model.inLibrary && deck.state.position > 0
                        ? " · Resume \(formatTrackTime(deck.state.position))"
                        : " · \(ext)"
                    HStack(spacing: 0) {
                        Button {
                            onOpenArtist(song)
                        } label: {
                            Text(selected.artist)
                                .font(.system(size: compactStage ? 12 : 13, weight: .medium))
                                .foregroundStyle(artistHovered ? champagne : silver)
                                .underline(artistHovered, color: champagne.opacity(0.7))
                                .lineLimit(1)
                                .minimumScaleFactor(0.88)
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            artistHovered = inside
                            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                        }
                        .help("View artist " + AlbumGrouping.primaryArtist(for: song))
                        .accessibilityLabel("View artist " + AlbumGrouping.primaryArtist(for: song))

                        Text(suffix)
                            .font(.system(size: compactStage ? 12 : 13, weight: .regular))
                            .foregroundStyle(silver.opacity(0.82))
                            .lineLimit(1)
                    }
                } else {
                    Text(heroSubtitle)
                        .font(.system(size: compactStage ? 12 : 13, weight: .regular))
                        .foregroundStyle(silver)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }

                if let statusLine = heroStatusLine {
                    Text(statusLine)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(champagne)
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.top, compactStage ? 16 : 20)
            .padding(.horizontal, 12)

            // Glowing warm-champagne scrubber (enabled strictly when track is loaded for seeking)
            if hasTrack || !deck.catalog.isEmpty {
                GlassScrubber(
                    trackID: deck.selected?.id,
                    position: deck.state.position,
                    duration: deck.state.duration,
                    enabled: deck.state.loaded && deck.state.duration > 0,
                    onSeek: { value in
                        model.seekTrack(value)
                    }
                )
                .frame(maxWidth: compactStage ? 310 : 386)
                .padding(.top, compactStage ? 16 : 20)
            } else if deck.client == nil {
                Button {
                    onOpenSettings()
                } label: {
                    Label("Connect Library", systemImage: "music.note.house")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .glassPill()
                }
                .buttonStyle(.plain)
                .padding(.top, 18)
            } else {
                Button {
                    model.pickMusic()
                } label: {
                    Label("Add Tracks", systemImage: "plus")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .glassPill()
                }
                .buttonStyle(.plain)
                .disabled(deck.importing || deck.client?.localImporter != true)
                .padding(.top, 18)
            }

            // Centered Frosted Transport Controls
            HStack(spacing: compactStage ? 14 : 18) {
                Button {
                    model.editPlan { $0.setShuffle(!$0.shuffle, current: deck.index) }
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(deck.plan.shuffle ? champagne : silver.opacity(0.85))
                        .frame(width: 32, height: 32)
                        .background(deck.plan.shuffle ? champagne.opacity(0.14) : .clear, in: Circle())
                }
                .buttonStyle(GlassIconPress())
                .disabled(deck.catalog.isEmpty)
                .help(deck.plan.shuffle ? "Turn shuffle off" : "Shuffle")
                .accessibilityLabel("Shuffle")
                .accessibilityValue(deck.plan.shuffle ? "On" : "Off")

                Button { model.skipTrack(-1) } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: compactStage ? 36 : 38, height: compactStage ? 36 : 38)
                        .glassCircle()
                }
                .buttonStyle(GlassIconPress())
                .disabled(!model.canSkipBack)
                .opacity(model.canSkipBack ? 1 : 0.42)
                .help("Previous track or restart")
                .accessibilityLabel("Previous track")

                Button(action: model.toggleTrack) {
                    ZStack {
                        Circle()
                            .fill(champagne.opacity(isPlayingLibrary ? 0.28 : 0.16))
                            .frame(width: compactStage ? 58 : 64, height: compactStage ? 58 : 64)
                            .blur(radius: 10)
                            .allowsHitTesting(false)

                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [ivory, champagne.opacity(0.94)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: compactStage ? 48 : 54, height: compactStage ? 48 : 54)
                            .overlay(
                                Circle()
                                    .strokeBorder(.white.opacity(0.72), lineWidth: 0.9)
                            )
                            .shadow(color: champagne.opacity(0.32), radius: 12, y: 4)
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)

                        Image(systemName: isPlayingLibrary ? "pause.fill" : "play.fill")
                            .font(.system(size: compactStage ? 18 : 20, weight: .bold))
                            .foregroundStyle(ink)
                            .offset(x: isPlayingLibrary ? 0 : 1.5)
                    }
                    .frame(width: compactStage ? 54 : 60, height: compactStage ? 54 : 60)
                }
                .buttonStyle(GlassIconPress())
                .disabled(!model.canToggleTrack)
                .opacity(model.canToggleTrack ? 1 : 0.45)
                .help(isPlayingLibrary ? "Pause" : deck.state.position > 0 ? "Resume" : "Play")
                .accessibilityLabel(isPlayingLibrary ? "Pause" : "Play")

                Button { model.skipTrack(1) } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: compactStage ? 36 : 38, height: compactStage ? 36 : 38)
                        .glassCircle()
                }
                .buttonStyle(GlassIconPress())
                .disabled(!model.canSkipForward)
                .opacity(model.canSkipForward ? 1 : 0.42)
                .help("Next track")
                .accessibilityLabel("Next track")

                Button {
                    model.editPlan { $0.mode = $0.mode.next }
                } label: {
                    Image(systemName: deck.plan.mode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(deck.plan.mode == .off ? silver.opacity(0.85) : champagne)
                        .frame(width: 32, height: 32)
                        .background(deck.plan.mode == .off ? .clear : champagne.opacity(0.14), in: Circle())
                }
                .buttonStyle(GlassIconPress())
                .disabled(deck.catalog.isEmpty)
                .help("Repeat " + deck.plan.mode.rawValue)
                .accessibilityLabel("Repeat")
                .accessibilityValue(deck.plan.mode.rawValue)
            }
            .padding(.top, compactStage ? 16 : 20)

            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var heroArtwork: some View {
        if let art = deck.art {
            Image(nsImage: art).resizable().scaledToFill()
        } else if let song = deck.selected?.song {
            CatalogCover(song: song, client: deck.client, side: artSize)
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.14, green: 0.15, blue: 0.22), Color(red: 0.08, green: 0.08, blue: 0.12)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Circle()
                    .strokeBorder(champagne.opacity(0.16), lineWidth: 1)
                    .frame(width: artSize * 0.62, height: artSize * 0.62)
                Circle()
                    .strokeBorder(champagne.opacity(0.26), lineWidth: 1)
                    .frame(width: artSize * 0.38, height: artSize * 0.38)
                Image(systemName: model.deviceIcon)
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(champagne.opacity(0.9))
            }
        }
    }

    private var heroTitle: String {
        if let selected = deck.selected { return selected.title }
        return model.route?.title ?? "AEQ System Audio"
    }

    private var heroSubtitle: String {
        if let selected = deck.selected {
            let ext = selected.song?.ext.uppercased() ?? "Audio"
            if !model.inLibrary && deck.state.position > 0 {
                return "\(selected.artist) · Resume \(formatTrackTime(deck.state.position))"
            }
            if !selected.artist.isEmpty {
                return "\(selected.artist) · \(ext)"
            }
            return ext
        }
        if model.playing {
            return String(format: "System Audio · %g kHz", model.rate / 1000)
        }
        return model.isEnhancedOn ? "System Audio Ready" : "Enhancement Off"
    }

    private var heroStatusLine: String? {
        if !deck.notice.isEmpty { return deck.notice }
        if !deck.importStatus.isEmpty { return deck.importStatus }
        return nil
    }
}

// MARK: - Right Translucent Glass Queue / Library / Albums Rail

struct GlassQueueRail: View {
    @ObservedObject var model: AudioModel
    @Binding var tab: RailTab
    @Binding var detail: RailCollectionKey?
    @Binding var selectedPlaylistID: String?
    @Binding var search: String
    @Binding var showSearch: Bool
    let animateLive: Bool
    var demoImporterEnabled: Bool = false

    @State private var hoveringGroup: String?
    @State private var hoveringPlaylistID: String?
    @State private var dragID = UUID()
    @State private var targetRow: Int?
    @State private var playlistDragID = UUID()
    @State private var playlistDropTarget: Int?
    @State private var showNewPlaylist = false
    @State private var renameTarget: PlaylistRenameRequest?
    @State private var deleteTarget: PlaylistDeleteRequest?
    @State private var addToPlaylistTarget: PlaylistAddRequest?
    @State private var addTracksTarget: PlaylistIDBox?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var railSegmentSpace

    private var railAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.88)
    }

    private var deck: Playback { model.deck }
    private var importerAvailable: Bool { deck.client?.localImporter == true || demoImporterEnabled }

    private var playSource: PlayOrder.Source {
        if !search.isEmpty { return .search }
        guard let detail else { return .library }
        return deck.browse == .artists ? .artist(detail.title) : .album(detail.title)
    }

    private func groupID(_ item: QueueEntry, isArtist: Bool) -> String {
        if isArtist {
            if let song = item.song {
                return AlbumGrouping.artistGroupKey(for: song)
            }
            return "artist:" + AlbumGrouping.normalizedArtist(AlbumGrouping.primaryArtistName(from: item.artist))
        }
        if let song = item.song {
            return AlbumGrouping.groupKey(for: song)
        }
        return "unknown:" + AlbumGrouping.normalizedArtist(AlbumGrouping.primaryArtistName(from: item.artist))
    }

    private func orderedAlbumIndices(_ indices: [Int], in catalog: [QueueEntry]) -> [Int] {
        indices.sorted { lhs, rhs in
            if let a = catalog[lhs].song, let b = catalog[rhs].song {
                return AlbumGrouping.trackOrder(a, b)
            }
            return catalog[lhs].title.localizedStandardCompare(catalog[rhs].title) == .orderedAscending
        }
    }

    private func countLabel(_ count: Int, _ unit: String = "track") -> String {
        "\(count) " + unit + (count == 1 ? "" : "s")
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.065))
            .frame(height: 0.5)
            .padding(.leading, 58)
            .padding(.trailing, 10)
    }

    private var canSyncPlaylists: Bool {
        deck.playlistClient != nil && !deck.playlistsUnsupported
    }

    private func openAddToPlaylist(title: String, trackIds: [String]) {
        guard !trackIds.isEmpty else { return }
        addToPlaylistTarget = PlaylistAddRequest(title: title, trackIds: trackIds)
    }

    private func openAddToPlaylist(for item: QueueEntry) {
        guard let id = item.song?.id else { return }
        openAddToPlaylist(title: item.title, trackIds: [id])
    }

    var body: some View {
        VStack(spacing: 10) {
            railHeader

            if showSearch {
                searchBar
            }

            if !deck.playlistNotice.isEmpty && (!deck.playlistsUnsupported || tab == .playlists) {
                playlistNoticeBanner
            }

            if deck.catalog.isEmpty && tab != .playlists {
                emptyRailState
            } else if deck.client == nil && tab == .playlists && deck.playlists.isEmpty {
                emptyRailState
            } else {
                ZStack {
                    switch tab {
                    case .upNext:
                        upNextList
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
                    case .library:
                        libraryList
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
                    case .albums:
                        albumsOrArtistsBrowser
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
                    case .playlists:
                        playlistsBrowser
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
                    }
                }
                .animation(railAnimation, value: tab)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, tab == .albums && detail == nil ? 0 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel(radius: 18)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onChange(of: tab) { _, newTab in
            withAnimation(railAnimation) {
                if newTab != .playlists { selectedPlaylistID = nil }
                if newTab == .library {
                    detail = nil
                    deck.browse = .tracks
                } else if newTab == .upNext {
                    detail = nil
                } else if newTab == .albums && deck.browse == .tracks {
                    deck.browse = .albums
                } else if newTab == .playlists {
                    detail = nil
                }
            }
            if newTab == .playlists, deck.playlistClient != nil {
                Task { await model.refreshPlaylists(silent: true) }
            }
        }
        .sheet(isPresented: $showNewPlaylist) {
            NewPlaylistSheet(model: model, initialTrackIds: [], subtitle: nil) { created in
                withAnimation(railAnimation) {
                    tab = .playlists
                    selectedPlaylistID = created.id
                }
            }
        }
        .sheet(item: $renameTarget) { target in
            RenamePlaylistSheet(model: model, playlistID: target.id, currentName: target.currentName)
        }
        .sheet(item: $addToPlaylistTarget) { request in
            AddToPlaylistSheet(model: model, title: request.title, trackIds: request.trackIds)
        }
        .sheet(item: $addTracksTarget) { box in
            if let playlist = model.resolvedPlaylist(box.id) {
                AddTracksToPlaylistSheet(model: model, playlist: playlist)
            }
        }
        .alert(
            deleteTarget.map { "Delete \"\($0.name)\"?" } ?? "Delete Playlist?",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { deleteTarget = nil }
            Button("Delete", role: .destructive) {
                guard let target = deleteTarget else { return }
                deleteTarget = nil
                Task {
                    let deleted = await model.deletePlaylist(target.id)
                    if deleted && selectedPlaylistID == target.id {
                        withAnimation(railAnimation) { selectedPlaylistID = nil }
                    }
                }
            }
        } message: {
            Text("This removes the playlist from your synced AEQ Library. Your audio files stay in Library.")
        }
    }

    private var playlistNoticeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(champagne)
            Text(deck.playlistNotice)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                withAnimation(railAnimation) { model.clearPlaylistNotice() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(silver)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notice")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(champagne.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(champagne.opacity(0.28), lineWidth: 0.7)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var railHeader: some View {
        HStack(spacing: 6) {
            // Segmented circular-cap glass pill with smooth sliding indicator: Up Next | Library | Albums | Playlists
            HStack(spacing: 1.5) {
                ForEach(RailTab.allCases, id: \.self) { item in
                    let selected = tab == item
                    Button {
                        withAnimation(railAnimation) {
                            detail = nil
                            if item != .playlists { selectedPlaylistID = nil }
                            else if tab == .playlists { selectedPlaylistID = nil }
                            tab = item
                            if item == .albums && deck.browse == .tracks {
                                deck.browse = .albums
                            }
                        }
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white.opacity(0.96) : silver)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8.5)
                            .frame(height: 27)
                            .background {
                                if selected {
                                    Capsule(style: .circular)
                                        .fill(Color.white.opacity(0.16))
                                        .overlay(
                                            Capsule(style: .circular)
                                                .strokeBorder(.white.opacity(0.16), lineWidth: 0.6)
                                        )
                                        .matchedGeometryEffect(id: "railSegmentPill", in: railSegmentSpace)
                                }
                            }
                            .contentShape(Capsule(style: .circular))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(2.5)
            .background(Color.black.opacity(0.24), in: Capsule(style: .circular))
            .overlay(
                Capsule(style: .circular)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
            )
            .fixedSize()

            Spacer(minLength: 2)

            HStack(spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showSearch.toggle()
                        if showSearch {
                            if tab == .upNext { tab = .library }
                            searchFocused = true
                        } else {
                            search = ""
                        }
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(showSearch ? champagne : .white.opacity(0.86))
                        .frame(width: 28, height: 28)
                        .glassCircle(tinted: showSearch)
                }
                .buttonStyle(GlassIconPress())
                .help("Search")
                .accessibilityLabel("Search library")

                Button { model.pickMusic() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 28, height: 28)
                        .glassCircle()
                }
                .buttonStyle(GlassIconPress())
                .disabled(deck.importing || !importerAvailable)
                .opacity(importerAvailable ? 1 : 0.45)
                .help(importerAvailable ? "Add tracks or folders to Library (⌘O)" : "Connect to local Library to import tracks")
                .accessibilityLabel("Add tracks")
            }
            .fixedSize()
        }
    }

    private var searchPlaceholder: String {
        if tab == .playlists {
            if let id = selectedPlaylistID, let playlist = model.resolvedPlaylist(id) {
                return "Search in " + playlist.name
            }
            return "Search playlists"
        }
        return detail.map { "Search in " + $0.title } ?? "Search title, artist or album"
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(silver)
            TextField(searchPlaceholder, text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($searchFocused)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(silver)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
        )
    }

    private var emptyRailState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "music.note.list")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(champagne.opacity(0.75))
            Text(deck.client == nil ? "Library not connected" : "Your Library is empty")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            Text(deck.client == nil
                 ? "Connect your local AEQ Library from the menu to browse tracks, albums, and queues."
                 : "Click + above to import FLAC, ALAC, WAV, or MP3 files.")
                .font(.system(size: 12))
                .foregroundStyle(silver)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Up Next Tab

    private var upNextList: some View {
        let catalog = deck.catalog
        let upcoming = deck.plan.upcoming
        let manualCount = deck.plan.manual.count

        return ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                if let selected = deck.selected {
                    trackRowWithMenu(
                        item: selected,
                        isSelected: true,
                        isPlaying: model.inLibrary && deck.state.isPlaying,
                        durationOverride: deck.state.duration > 0 ? deck.state.duration : selected.duration,
                        action: {
                            if !model.inLibrary || !deck.state.isPlaying { model.toggleTrack() }
                        }
                    )
                    .padding(.bottom, 4)
                }

                if upcoming.isEmpty && deck.selected == nil {
                    Text("No upcoming tracks")
                        .font(.system(size: 13))
                        .foregroundStyle(silver)
                        .padding(.vertical, 32)
                } else {
                    ForEach(upcoming.indices, id: \.self) { offset in
                        let trackIndex = upcoming[offset]
                        if catalog.indices.contains(trackIndex) {
                            let item = catalog[trackIndex]
                            if manualCount > 0 && offset == 0 {
                                sectionBar(title: "Queued · \(manualCount)", showClear: true)
                            } else if manualCount > 0 && offset == manualCount {
                                sectionBar(title: "Next from \(deck.plan.source.name)", showClear: false)
                            }

                            upNextRow(item, at: offset, manualCount: manualCount)

                            if offset < upcoming.count - 1 {
                                rowDivider
                            }
                        }
                    }
                }
            }
        }
    }

    private func sectionBar(title: String, showClear: Bool) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(champagne.opacity(0.86))
                .textCase(.uppercase)
                .tracking(0.6)
            Spacer()
            if showClear {
                Button("Clear") {
                    model.editPlan { $0.clear() }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(silver)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    // Keep Move Up / Remove as sibling controls beside the Play row button (never nested inside a Button label).
    private func upNextRow(_ item: QueueEntry, at offset: Int, manualCount: Int) -> some View {
        let isManual = offset < manualCount
        return HStack(spacing: 4) {
            trackRowWithMenu(
                item: item,
                isSelected: false,
                isPlaying: false,
                durationOverride: item.duration,
                showHoverOverflow: !isManual,
                action: {
                    model.skipTrack(1, offset: offset)
                }
            )

            if isManual {
                HStack(spacing: 2) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11))
                        .foregroundStyle(silver.opacity(0.75))
                        .draggable(dragID.uuidString + "/" + String(offset))
                        .help("Drag to reorder")
                        .accessibilityHidden(true)
                    Button {
                        model.editPlan { $0.move(offset, to: offset - 1) }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 22, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(silver)
                    .disabled(offset == 0)
                    .opacity(offset == 0 ? 0.3 : 1)
                    .help("Move up")
                    .accessibilityLabel("Move \(item.title) up in queue")

                    Button {
                        model.editPlan { $0.remove(offset) }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 22, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(silver)
                    .help("Remove from queue")
                    .accessibilityLabel("Remove \(item.title) from queue")
                }
                .padding(.trailing, 4)
            }
        }
        .background(
            champagne.opacity(targetRow == offset ? 0.14 : 0),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .dropDestination(for: String.self) { payload, _ in
            guard isManual, let value = payload.first,
                  value.hasPrefix(dragID.uuidString + "/"),
                  let source = Int(value.dropFirst(dragID.uuidString.count + 1)),
                  deck.plan.manual.indices.contains(source) else { return false }
            model.editPlan { $0.move(source, to: offset) }
            return true
        } isTargeted: { hovering in
            if hovering && isManual { targetRow = offset }
            else if targetRow == offset { targetRow = nil }
        }
    }

    // MARK: Library Tab

    private var filteredTracks: [Int] {
        let catalog = deck.catalog
        let isArtist = deck.browse == .artists
        let matched = catalog.indices.filter { i in
            let item = catalog[i]
            return (detail == nil || groupID(item, isArtist: isArtist) == detail?.id) &&
                (search.isEmpty || [item.title, item.artist, item.song?.album ?? "", item.song?.albumArtist ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(search) })
        }
        if detail != nil && !isArtist {
            return orderedAlbumIndices(matched, in: catalog)
        }
        return matched
    }

    private var libraryList: some View {
        let catalog = deck.catalog
        let tracks = filteredTracks
        return VStack(spacing: 8) {
            HStack(spacing: 7) {
                Text(countLabel(tracks.count))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(silver)
                Spacer(minLength: 4)
                if importerAvailable {
                    Button { model.pickMusic() } label: {
                        Label("Add tracks", systemImage: "plus")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.90))
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .glassPill()
                    }
                    .buttonStyle(GlassIconPress())
                    .disabled(deck.importing)
                }
                Button {
                    model.playSelection(tracks, shuffled: false, source: playSource)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(champagne, in: Capsule(style: .circular))
                }
                .buttonStyle(GlassIconPress())
                .disabled(tracks.isEmpty)

                Button {
                    model.playSelection(tracks, shuffled: true, source: playSource)
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 24, height: 24)
                        .glassCircle()
                }
                .buttonStyle(GlassIconPress())
                .disabled(tracks.isEmpty)
                .help("Shuffle library")
                .accessibilityLabel("Shuffle library")
            }
            .padding(.horizontal, 4)

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(tracks.indices, id: \.self) { pos in
                        let idx = tracks[pos]
                        let item = catalog[idx]
                        let isSelected = idx == deck.index
                        let nextSelected = (pos + 1 < tracks.count) && (tracks[pos + 1] == deck.index)
                        trackRowWithMenu(
                            item: item,
                            isSelected: isSelected,
                            isPlaying: isSelected && model.inLibrary && deck.state.isPlaying,
                            durationOverride: isSelected && deck.state.duration > 0 ? deck.state.duration : item.duration,
                            action: {
                                model.playSelection(tracks, first: idx, shuffled: deck.plan.shuffle, source: playSource)
                            }
                        )

                        if pos < tracks.count - 1 && !isSelected && !nextSelected {
                            rowDivider
                        } else if isSelected && pos < tracks.count - 1 {
                            Spacer().frame(height: 3)
                        }
                    }
                }
            }
            .overlay {
                if tracks.isEmpty {
                    Text("No matching tracks")
                        .font(.system(size: 13))
                        .foregroundStyle(silver)
                }
            }
        }
    }

    // MARK: Albums & Artists Browser

    private var albumsOrArtistsBrowser: some View {
        let catalog = deck.catalog
        let tracks = filteredTracks
        let isArtists = deck.browse == .artists
        let groupedCollections: [(key: RailCollectionKey, indices: [Int])] = {
            guard detail == nil else { return [] }
            let raw = Dictionary(grouping: tracks) { groupID(catalog[$0], isArtist: isArtists) }
            return raw.compactMap { id, rawIndices in
                let sortedIndices = isArtists ? rawIndices : orderedAlbumIndices(rawIndices, in: catalog)
                guard let first = sortedIndices.first else { return nil }
                let songs = sortedIndices.compactMap { catalog[$0].song }
                let key: RailCollectionKey
                if isArtists {
                    let name = songs.isEmpty
                        ? AlbumGrouping.primaryArtistName(from: catalog[first].artist)
                        : AlbumGrouping.displayPrimaryArtist(for: songs, fallback: "")
                    key = RailCollectionKey(id: id, title: name.isEmpty ? "Unknown Artist" : name, artist: "")
                } else {
                    let title = AlbumGrouping.displayTitle(for: songs, fallback: "Unknown Album")
                    let artist = AlbumGrouping.displayArtist(for: songs, fallback: "")
                    key = RailCollectionKey(id: id, title: title, artist: artist)
                }
                return (key: key, indices: sortedIndices)
            }.sorted { lhs, rhs in
                let cmp = lhs.key.title.localizedStandardCompare(rhs.key.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                let acmp = lhs.key.artist.localizedStandardCompare(rhs.key.artist)
                if acmp != .orderedSame { return acmp == .orderedAscending }
                return lhs.key.id < rhs.key.id
            }
        }()

        return ZStack {
            if let currentDetail = detail {
                VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(railAnimation) {
                            detail = nil
                            search = ""
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(isArtists ? "Artists" : "Albums")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(champagne)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Text(countLabel(tracks.count))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(silver)
                }
                .padding(.horizontal, 4)

                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        if let first = tracks.first, let song = catalog[first].song {
                            collectionHero(currentDetail, song: song, tracks: tracks, isArtist: isArtists)
                                .padding(.bottom, 10)
                        }
                        ForEach(tracks.indices, id: \.self) { pos in
                            let idx = tracks[pos]
                            let item = catalog[idx]
                            let isSelected = idx == deck.index
                            let nextSelected = (pos + 1 < tracks.count) && (tracks[pos + 1] == deck.index)
                            trackRowWithMenu(
                                item: item,
                                isSelected: isSelected,
                                isPlaying: isSelected && model.inLibrary && deck.state.isPlaying,
                                durationOverride: isSelected && deck.state.duration > 0 ? deck.state.duration : item.duration,
                                action: {
                                    model.playSelection(tracks, first: idx, shuffled: deck.plan.shuffle, source: playSource)
                                }
                            )

                            if pos < tracks.count - 1 && !isSelected && !nextSelected {
                                rowDivider
                            }
                        }
                    }
                    .padding(.bottom, 12)
                }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else {
                VStack(spacing: 8) {
                // Fixed-height (26pt) non-repeating sub-header so Albums <-> Artists switching causes zero vertical jump.
                HStack(spacing: 8) {
                    if isArtists {
                        Button {
                            withAnimation(railAnimation) { deck.browse = .albums }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(champagne)
                                Text("Artists")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.94))
                            }
                            .frame(height: 26)
                        }
                        .buttonStyle(.plain)
                        .help("Back to Albums")
                        .accessibilityLabel("Back to Albums")
                        Spacer()
                        Text(countLabel(groupedCollections.count, "artist"))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(silver)
                    } else {
                        Text(countLabel(groupedCollections.count, "album"))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(silver)
                        Spacer()
                        Button {
                            withAnimation(railAnimation) { deck.browse = .artists }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "person.2")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text("Artists")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(silver)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .glassPill()
                        }
                        .buttonStyle(GlassIconPress())
                    }
                }
                .frame(height: 26)
                .padding(.horizontal, 4)

                // Borderless gallery tiles with generous 12pt shadow inset (zero clipped shadow rectangles!) + smooth 52pt fade
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 14)], spacing: 14) {
                        ForEach(groupedCollections, id: \.key.id) { group in
                            if let first = group.indices.first, let song = catalog[first].song {
                                albumGridCard(key: group.key, song: song, indices: group.indices, isArtist: isArtists)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 48)
                }
                .padding(.horizontal, -12)
                .padding(.top, -8)
                .mask(
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.0),
                                .init(color: .black.opacity(0.55), location: 0.35),
                                .init(color: .clear, location: 0.80),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 64)
                    }
                )
                .overlay {
                    if groupedCollections.isEmpty {
                        Text("No matching " + (isArtists ? "artists" : "albums"))
                            .font(.system(size: 13))
                            .foregroundStyle(silver)
                    }
                }
                }
                .id(isArtists ? "artists-grid" : "albums-grid")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(railAnimation, value: detail?.id)
        .animation(railAnimation, value: deck.browse)
    }

    // Borderless at rest (eliminates double-framing); subtle frosted frame appears only on hover.
    private func albumGridCard(key: RailCollectionKey, song: OwnedSong, indices: [Int], isArtist: Bool) -> some View {
        let isCurrentGroup = deck.index.map { indices.contains($0) } == true
        let isHovered = hoveringGroup == key.id
        return Button {
            withAnimation(railAnimation) {
                detail = key
                search = ""
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        GeometryReader { geo in
                            let cover = CatalogCover(song: song, client: deck.client, side: geo.size.width)
                            if isArtist {
                                cover
                                    .clipShape(Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                            } else {
                                cover
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(
                                                LinearGradient(
                                                    colors: [.white.opacity(0.22), .white.opacity(0.06)],
                                                    startPoint: .top,
                                                    endPoint: .bottom
                                                ),
                                                lineWidth: 0.75
                                            )
                                    )
                            }
                        }
                    }
                    .shadow(color: .black.opacity(0.22), radius: 5, y: 2.5)
                    .overlay(alignment: .bottomTrailing) {
                        if isCurrentGroup {
                            EqualizerBars(meter: model.meter, active: model.inLibrary && deck.state.isPlaying, color: ink, animated: animateLive)
                                .padding(6)
                                .background(champagne, in: Circle())
                                .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                                .padding(7)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isHovered {
                            Button {
                                model.playSelection(
                                    indices,
                                    shuffled: false,
                                    source: isArtist ? .artist(key.title) : .album(key.title)
                                )
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(ink)
                                    .frame(width: 28, height: 28)
                                    .background(champagne, in: Circle())
                                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                            }
                            .buttonStyle(.plain)
                            .padding(7)
                            .help("Play " + key.title)
                        }
                    }

                VStack(alignment: .leading, spacing: 2) {
                    Text(key.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isCurrentGroup ? champagne : .white.opacity(0.94))
                        .lineLimit(1)
                    Text(isArtist ? countLabel(indices.count) : (key.artist.isEmpty ? countLabel(indices.count) : key.artist))
                        .font(.system(size: 11))
                        .foregroundStyle(silver)
                        .lineLimit(1)
                }
                .padding(.horizontal, 2)
            }
            .padding(4)
            .background(
                Color.white.opacity(isHovered ? 0.08 : 0),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(isHovered ? 0.14 : 0), lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
        .onHover { inside in hoveringGroup = inside ? key.id : nil }
        .contextMenu {
            Button("Play") {
                model.playSelection(indices, shuffled: false, source: isArtist ? .artist(key.title) : .album(key.title))
            }
            Button("Shuffle") {
                model.playSelection(indices, shuffled: true, source: isArtist ? .artist(key.title) : .album(key.title))
            }
            let trackIds = indices.compactMap { deck.catalog.indices.contains($0) ? deck.catalog[$0].song?.id : nil }
            if !trackIds.isEmpty && !deck.playlistsUnsupported {
                Divider()
                Button(isArtist ? "Add Artist Tracks to Playlist…" : "Add Album to Playlist…") {
                    openAddToPlaylist(title: key.title, trackIds: trackIds)
                }
            }
        }
    }

    private func collectionHero(_ key: RailCollectionKey, song: OwnedSong, tracks: [Int], isArtist: Bool) -> some View {
        let collectionTrackIds = tracks.compactMap { deck.catalog.indices.contains($0) ? deck.catalog[$0].song?.id : nil }
        return HStack(spacing: 14) {
            Group {
                if isArtist {
                    CatalogCover(song: song, client: deck.client, side: 74)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
                } else {
                    CatalogCover(song: song, client: deck.client, side: 74)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(key.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white.opacity(0.96))
                    .lineLimit(1)
                Text((key.artist.isEmpty ? "" : key.artist + " · ") + countLabel(tracks.count))
                    .font(.system(size: 12))
                    .foregroundStyle(silver)
                    .lineLimit(1)
                HStack(spacing: 7) {
                    Button {
                        model.playSelection(tracks, shuffled: false, source: playSource)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(ink)
                            .padding(.horizontal, 12)
                            .frame(height: 25)
                            .background(champagne, in: Capsule(style: .circular))
                    }
                    Button {
                        model.playSelection(tracks, shuffled: true, source: playSource)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .frame(height: 25)
                            .glassPill()
                    }
                    if !collectionTrackIds.isEmpty && !deck.playlistsUnsupported {
                        Button {
                            openAddToPlaylist(title: key.title, trackIds: collectionTrackIds)
                        } label: {
                            Image(systemName: "text.badge.plus")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 26, height: 25)
                                .glassCircle()
                        }
                        .help(isArtist ? "Add artist tracks to playlist" : "Add album to playlist")
                        .accessibilityLabel(isArtist ? "Add artist tracks to playlist" : "Add album to playlist")
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 3)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            LinearGradient(
                colors: [champagne.opacity(0.12), Color.white.opacity(0.03)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
        )
    }

    // MARK: Playlists Tab (List & Detail)

    private var playlistsBrowser: some View {
        let filteredPlaylists: [SyncedPlaylist] = {
            if search.isEmpty { return deck.playlists }
            return deck.playlists.filter { $0.name.localizedCaseInsensitiveContains(search) }
        }()

        return ZStack {
            if let playlistID = selectedPlaylistID, let activePlaylist = model.resolvedPlaylist(playlistID) {
                playlistDetailView(activePlaylist)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else {
                playlistsListView(filteredPlaylists)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(railAnimation, value: selectedPlaylistID)
    }

    private func playlistsListView(_ playlists: [SyncedPlaylist]) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(countLabel(playlists.count, "playlist"))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(silver)
                if deck.playlistsLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(champagne)
                }
                Spacer(minLength: 4)
                Button {
                    showNewPlaylist = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(champagne)
                        Text("New Playlist")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .glassPill()
                }
                .buttonStyle(GlassIconPress())
                .disabled(!canSyncPlaylists)
                .opacity(canSyncPlaylists ? 1 : 0.45)
                .help(canSyncPlaylists ? "Create a new synced playlist" : "Connect to a Library server with playlists enabled")
            }
            .frame(height: 26)
            .padding(.horizontal, 4)

            if deck.playlistsUnsupported {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(champagne.opacity(0.75))
                    Text("Playlists Unavailable")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Text("This Library server version does not expose /v1/playlists yet. Update the server to sync playlists.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(silver)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                    Button("Retry") {
                        Task { await model.refreshPlaylists() }
                    }
                    .buttonStyle(Press())
                    .padding(.top, 2)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if playlists.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "music.note.list")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(champagne.opacity(0.78))
                    Text(search.isEmpty ? "No Playlists Yet" : "No Matching Playlists")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Text(search.isEmpty
                         ? "Build ordered listening sessions that stay synced across Mac and iPhone."
                         : "Try a different search term.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(silver)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                    if search.isEmpty && canSyncPlaylists {
                        Button {
                            showNewPlaylist = true
                        } label: {
                            Label("New Playlist", systemImage: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ink)
                                .padding(.horizontal, 14)
                                .frame(height: 28)
                                .background(champagne, in: Capsule(style: .circular))
                        }
                        .buttonStyle(GlassIconPress())
                        .padding(.top, 2)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(playlists) { playlist in
                            playlistRowCard(playlist)
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
    }

    private func playlistRowCard(_ playlist: SyncedPlaylist) -> some View {
        let isActiveSource = deck.plan.source == .playlist(playlist.name)
        let isHovered = hoveringPlaylistID == playlist.id
        let durationText = formatPlaylistDuration(playlist.totalDuration)
        let metaText = durationText.isEmpty
            ? countLabel(playlist.trackCount)
            : "\(countLabel(playlist.trackCount)) · \(durationText)"

        return HStack(spacing: 6) {
            Button {
                let hasCachedDetail = deck.playlistDetails[playlist.id]?.tracks != nil
                withAnimation(railAnimation) {
                    selectedPlaylistID = playlist.id
                    search = ""
                }
                Task { _ = await model.loadPlaylist(playlist.id, silent: hasCachedDetail) }
            } label: {
                HStack(spacing: 11) {
                    PlaylistMosaicArtwork(
                        playlist: playlist,
                        catalog: deck.catalog,
                        client: deck.client,
                        side: 48,
                        cornerRadius: 10
                    )
                    .overlay(alignment: .bottomTrailing) {
                        if isActiveSource {
                            EqualizerBars(meter: model.meter, active: model.inLibrary && deck.state.isPlaying, color: ink, animated: animateLive)
                                .padding(4)
                                .background(champagne, in: Circle())
                                .shadow(color: .black.opacity(0.35), radius: 4, y: 1.5)
                                .padding(4)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(playlist.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(isActiveSource ? champagne : .white.opacity(0.95))
                            .lineLimit(1)
                        Text(metaText)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(silver)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open playlist \(playlist.name), \(metaText)")

            HStack(spacing: 5) {
                Button {
                    model.playPlaylist(playlist, shuffled: false)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(isHovered || isActiveSource ? ink : .white.opacity(0.88))
                        .offset(x: 0.5)
                        .frame(width: 26, height: 26)
                        .background(
                            isHovered || isActiveSource ? champagne : Color.white.opacity(0.085),
                            in: Circle()
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isHovered || isActiveSource ? Color.clear : Color.white.opacity(0.18),
                                    lineWidth: 0.7
                                )
                        )
                }
                .buttonStyle(GlassIconPress())
                .disabled(playlist.trackCount == 0 || deck.draining || deck.saving)
                .opacity(playlist.trackCount == 0 ? 0.35 : 1)
                .help("Play \(playlist.name)")
                .accessibilityLabel("Play \(playlist.name)")

                Menu {
                    Button("Play") { model.playPlaylist(playlist, shuffled: false) }
                        .disabled(playlist.trackCount == 0)
                    Button("Shuffle") { model.playPlaylist(playlist, shuffled: true) }
                        .disabled(playlist.trackCount == 0)
                    if canSyncPlaylists {
                        Divider()
                        Button("Rename…") {
                            renameTarget = PlaylistRenameRequest(id: playlist.id, currentName: playlist.name)
                        }
                        Button("Delete…", role: .destructive) {
                            deleteTarget = PlaylistDeleteRequest(id: playlist.id, name: playlist.name)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(silver)
                        .frame(width: 26, height: 26)
                        .glassCircle()
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Playlist options")
                .accessibilityLabel("More options for \(playlist.name)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(isActiveSource ? Color.white.opacity(0.10) : (isHovered ? Color.white.opacity(0.065) : Color.white.opacity(0.032)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    isActiveSource ? champagne.opacity(0.28) : Color.white.opacity(isHovered ? 0.14 : 0.08),
                    lineWidth: 0.7
                )
        )
        .onHover { inside in hoveringPlaylistID = inside ? playlist.id : nil }
        .contextMenu {
            Button("Play") { model.playPlaylist(playlist, shuffled: false) }
                .disabled(playlist.trackCount == 0)
            Button("Shuffle") { model.playPlaylist(playlist, shuffled: true) }
                .disabled(playlist.trackCount == 0)
            if canSyncPlaylists {
                Divider()
                Button("Rename…") {
                    renameTarget = PlaylistRenameRequest(id: playlist.id, currentName: playlist.name)
                }
                Button("Delete…", role: .destructive) {
                    deleteTarget = PlaylistDeleteRequest(id: playlist.id, name: playlist.name)
                }
            }
        }
    }

    private func playlistDetailView(_ playlist: SyncedPlaylist) -> some View {
        let allEntries = model.playlistEntries(for: playlist)
        let isFiltered = !search.isEmpty
        let visibleEntries = isFiltered
            ? allEntries.filter { row in
                [row.entry.title, row.entry.artist, row.entry.song?.album ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(search) }
            }
            : allEntries
        let durationText = formatPlaylistDuration(playlist.totalDuration)
        let metaText = durationText.isEmpty
            ? countLabel(playlist.trackCount)
            : "\(countLabel(playlist.trackCount)) · \(durationText)"
        let orderedTrackIds = playlist.tracks?.map(\.id) ?? playlist.trackIds
        let isBusy = deck.playlistBusyID == playlist.id

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(railAnimation) {
                        selectedPlaylistID = nil
                        search = ""
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Playlists")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(champagne)
                }
                .buttonStyle(.plain)

                Spacer()

                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(champagne)
                }
                Text(countLabel(visibleEntries.count))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(silver)
            }
            .padding(.horizontal, 4)

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    playlistHero(playlist, metaText: metaText)
                        .padding(.bottom, 10)

                    if visibleEntries.isEmpty {
                        VStack(spacing: 10) {
                            Text(isFiltered ? "No matching tracks in this playlist" : "This playlist has no tracks yet")
                                .font(.system(size: 12.5))
                                .foregroundStyle(silver)
                                .padding(.top, 22)
                            if !isFiltered && canSyncPlaylists {
                                Button {
                                    addTracksTarget = PlaylistIDBox(id: playlist.id)
                                } label: {
                                    Label("Add Tracks", systemImage: "plus")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .padding(.horizontal, 12)
                                        .frame(height: 26)
                                        .glassPill()
                                }
                                .buttonStyle(GlassIconPress())
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    } else {
                        ForEach(visibleEntries.indices, id: \.self) { offset in
                            let row = visibleEntries[offset]
                            let isSelected = row.catalogIndex != nil && row.catalogIndex == deck.index && deck.plan.source == .playlist(playlist.name)
                            let nextSelected = (offset + 1 < visibleEntries.count)
                                && visibleEntries[offset + 1].catalogIndex != nil
                                && visibleEntries[offset + 1].catalogIndex == deck.index
                                && deck.plan.source == .playlist(playlist.name)

                            playlistTrackRow(
                                playlist: playlist,
                                orderedTrackIds: orderedTrackIds,
                                row: row,
                                totalCount: allEntries.count,
                                isSelected: isSelected,
                                canReorder: !isFiltered && canSyncPlaylists && !isBusy
                            )

                            if offset < visibleEntries.count - 1 && !isSelected && !nextSelected {
                                rowDivider
                            }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    private func playlistHero(_ playlist: SyncedPlaylist, metaText: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 13) {
                PlaylistMosaicArtwork(
                    playlist: playlist,
                    catalog: deck.catalog,
                    client: deck.client,
                    side: 74,
                    cornerRadius: 12
                )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 6) {
                        Text(playlist.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white.opacity(0.96))
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        if canSyncPlaylists {
                            Menu {
                                Button("Rename…") {
                                    renameTarget = PlaylistRenameRequest(id: playlist.id, currentName: playlist.name)
                                }
                                Divider()
                                Button("Delete Playlist…", role: .destructive) {
                                    deleteTarget = PlaylistDeleteRequest(id: playlist.id, name: playlist.name)
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(silver)
                                    .frame(width: 26, height: 26)
                                    .glassCircle()
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Playlist options")
                            .accessibilityLabel("Playlist options")
                        }
                    }
                    Text(metaText)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(silver)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 7) {
                Button {
                    model.playPlaylist(playlist, shuffled: false)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background(champagne, in: Capsule(style: .circular))
                }
                .buttonStyle(GlassIconPress())
                .disabled(playlist.trackCount == 0 || deck.draining || deck.saving)
                .opacity(playlist.trackCount == 0 ? 0.45 : 1)

                Button {
                    model.playPlaylist(playlist, shuffled: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .glassPill()
                }
                .buttonStyle(GlassIconPress())
                .disabled(playlist.trackCount == 0 || deck.draining || deck.saving)
                .opacity(playlist.trackCount == 0 ? 0.45 : 1)

                if canSyncPlaylists {
                    Button {
                        addTracksTarget = PlaylistIDBox(id: playlist.id)
                    } label: {
                        Label("Add Tracks", systemImage: "plus")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .glassPill()
                    }
                    .buttonStyle(GlassIconPress())
                    .disabled(deck.catalog.isEmpty)
                    .opacity(deck.catalog.isEmpty ? 0.45 : 1)
                }

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(
            LinearGradient(
                colors: [champagne.opacity(0.12), Color.white.opacity(0.03)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
        )
    }

    private func playlistTrackRow(
        playlist: SyncedPlaylist,
        orderedTrackIds: [String],
        row: (position: Int, catalogIndex: Int?, entry: QueueEntry),
        totalCount: Int,
        isSelected: Bool,
        canReorder: Bool
    ) -> some View {
        let pos = row.position
        let moveUp: () -> Void = {
            guard pos > 0, orderedTrackIds.indices.contains(pos) else { return }
            var next = orderedTrackIds
            next.swapAt(pos, pos - 1)
            Task { _ = await model.reorderPlaylist(playlist.id, trackIds: next) }
        }
        let moveDown: () -> Void = {
            guard pos + 1 < orderedTrackIds.count, orderedTrackIds.indices.contains(pos) else { return }
            var next = orderedTrackIds
            next.swapAt(pos, pos + 1)
            Task { _ = await model.reorderPlaylist(playlist.id, trackIds: next) }
        }
        let removeRow: () -> Void = {
            Task { _ = await model.removePlaylistTrack(playlist.id, at: pos) }
        }

        return HStack(spacing: 4) {
            if canReorder {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10.5))
                    .foregroundStyle(silver.opacity(0.60))
                    .frame(width: 16, height: 28)
                    .draggable(playlistDragID.uuidString + "/" + String(pos))
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
            }

            trackRowCard(
                item: row.entry,
                isSelected: isSelected,
                isPlaying: isSelected && model.inLibrary && deck.state.isPlaying,
                durationOverride: isSelected && deck.state.duration > 0 ? deck.state.duration : row.entry.duration,
                action: {
                    model.playPlaylist(playlist, startingAt: pos, shuffled: deck.plan.shuffle)
                }
            )
            .contextMenu {
                QueueActions(
                    model: model,
                    item: row.entry,
                    onAddToPlaylist: deck.playlistsUnsupported ? nil : { openAddToPlaylist(for: row.entry) }
                )
                if canReorder {
                    Divider()
                    Button("Move Up", action: moveUp).disabled(pos == 0)
                    Button("Move Down", action: moveDown).disabled(pos >= totalCount - 1)
                    Divider()
                    Button("Remove from Playlist", role: .destructive, action: removeRow)
                }
            }

            if canReorder {
                Menu {
                    Button("Move Up", action: moveUp).disabled(pos == 0)
                    Button("Move Down", action: moveDown).disabled(pos >= totalCount - 1)
                    if !deck.playlistsUnsupported {
                        Button("Add to Playlist…") { openAddToPlaylist(for: row.entry) }
                    }
                    Divider()
                    Button("Remove from Playlist", role: .destructive, action: removeRow)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(silver.opacity(0.82))
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Track options")
                .accessibilityLabel("Options for \(row.entry.title)")
            }
        }
        .background(
            champagne.opacity(playlistDropTarget == pos ? 0.16 : 0),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .dropDestination(for: String.self) { payload, _ in
            guard canReorder,
                  let value = payload.first,
                  value.hasPrefix(playlistDragID.uuidString + "/"),
                  let source = Int(value.dropFirst(playlistDragID.uuidString.count + 1)),
                  source != pos,
                  orderedTrackIds.indices.contains(source),
                  orderedTrackIds.indices.contains(pos) else { return false }
            var next = orderedTrackIds
            let moved = next.remove(at: source)
            next.insert(moved, at: pos)
            Task { _ = await model.reorderPlaylist(playlist.id, trackIds: next) }
            return true
        } isTargeted: { hovering in
            if hovering && canReorder { playlistDropTarget = pos }
            else if playlistDropTarget == pos { playlistDropTarget = nil }
        }
    }

    // MARK: Shared Track Row Card

    private func trackRowWithMenu(
        item: QueueEntry,
        isSelected: Bool,
        isPlaying: Bool,
        durationOverride: Double?,
        showHoverOverflow: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        TrackRowOverflowWrapper(
            item: item,
            model: model,
            showHoverOverflow: showHoverOverflow && item.song != nil,
            playlistsEnabled: !deck.playlistsUnsupported,
            onAddToPlaylist: { openAddToPlaylist(for: item) }
        ) {
            trackRowCard(
                item: item,
                isSelected: isSelected,
                isPlaying: isPlaying,
                durationOverride: durationOverride,
                action: action
            )
        }
        .contextMenu {
            QueueActions(
                model: model,
                item: item,
                onAddToPlaylist: deck.playlistsUnsupported ? nil : { openAddToPlaylist(for: item) }
            )
        }
    }

    private func trackRowCard(
        item: QueueEntry,
        isSelected: Bool,
        isPlaying: Bool,
        durationOverride: Double?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Group {
                    if let song = item.song {
                        CatalogCover(song: song, client: deck.client, side: 38)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 38, height: 38)
                            .overlay(Image(systemName: "music.note").foregroundStyle(silver))
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
                )

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.white.opacity(isSelected ? 0.98 : 0.90))
                        .lineLimit(1)
                    Text(item.artist)
                        .font(.system(size: 11.5))
                        .foregroundStyle(silver)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    EqualizerBars(meter: model.meter, active: isPlaying, color: champagne, animated: animateLive)
                }

                let rightText = rowRightLabel(item: item, duration: durationOverride)
                if !rightText.isEmpty {
                    Text(rightText)
                        .font(.system(size: 12, weight: .regular).monospacedDigit())
                        .foregroundStyle(isSelected ? .white.opacity(0.84) : silver.opacity(0.86))
                        .frame(minWidth: 34, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.105) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.white.opacity(0.13) : Color.clear, lineWidth: 0.7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(RowHoverPress())
        .disabled(deck.draining || deck.saving)
        .accessibilityLabel((isPlaying ? "Playing " : "Play ") + item.title + " by " + item.artist)
    }

    private func rowRightLabel(item: QueueEntry, duration: Double?) -> String {
        if let duration, duration > 0 {
            return formatTrackTime(duration)
        }
        return ""
    }
}

private struct RowHoverPress: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.12 : hovered ? 0.055 : 0))
            )
            .onHover { hovered = $0 }
    }
}

private struct TrackRowOverflowWrapper<Row: View>: View {
    let item: QueueEntry
    let model: AudioModel
    let showHoverOverflow: Bool
    let playlistsEnabled: Bool
    let onAddToPlaylist: () -> Void
    @ViewBuilder let row: Row

    @State private var hovered = false

    private func enqueue(_ first: Bool) {
        guard let i = model.deck.catalog.firstIndex(where: { $0.id == item.id }) else { return }
        model.editPlan { $0.enqueue(i, first: first) }
    }

    var body: some View {
        HStack(spacing: 2) {
            row
            if showHoverOverflow && hovered {
                Menu {
                    Button("Play Next") { enqueue(true) }
                    Button("Add to Queue") { enqueue(false) }
                    if playlistsEnabled {
                        Divider()
                        Button("Add to Playlist…", action: onAddToPlaylist)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(silver)
                        .frame(width: 24, height: 24)
                        .glassCircle()
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.trailing, 4)
                .help("Track options")
                .accessibilityLabel("More actions for \(item.title)")
            }
        }
        .onHover { hovered = $0 }
    }
}

private struct QueueActions: View {
    let model: AudioModel
    let item: QueueEntry
    var onAddToPlaylist: (() -> Void)? = nil

    private func add(_ first: Bool) {
        guard let i = model.deck.catalog.firstIndex(where: { $0.id == item.id }) else { return }
        model.editPlan { $0.enqueue(i, first: first) }
    }

    var body: some View {
        Button("Play Next") { add(true) }
        Button("Add to Queue") { add(false) }
        if let onAddToPlaylist, item.song != nil {
            Divider()
            Button("Add to Playlist…", action: onAddToPlaylist)
        }
    }
}

// MARK: - 2x2 Playlist Mosaic Artwork

private struct PlaylistArtworkTile: View {
    let song: OwnedSong
    let client: LibraryClient?
    @State private var loaded: CGImage?

    var body: some View {
        Group {
            if let image = loaded ?? client?.covers.image(song.id) {
                Image(nsImage: NSImage(cgImage: image, size: .zero))
                    .resizable()
                    .scaledToFill()
            } else {
                let hash = song.id.utf8.reduce(UInt64(5381)) { (($0 << 5) &+ $0) &+ UInt64($1) }
                let hue = Double(hash % 360) / 360.0
                LinearGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.34, brightness: 0.28),
                        Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1.0), saturation: 0.26, brightness: 0.14)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .clipped()
        .task(id: song.id) {
            loaded = nil
            if let image = try? await client?.cover(song), !Task.isCancelled {
                loaded = image
            }
        }
    }
}

struct PlaylistMosaicArtwork: View {
    let playlist: SyncedPlaylist
    let catalog: [QueueEntry]
    let client: LibraryClient?
    var side: CGFloat = 48
    var cornerRadius: CGFloat = 10

    private var coverSongs: [OwnedSong] {
        let lookup = Dictionary(catalog.compactMap { entry in
            entry.song.map { ($0.id, $0) }
        }, uniquingKeysWith: { first, _ in first })

        let candidates = playlist.artworkTrackIds.isEmpty ? playlist.trackIds : playlist.artworkTrackIds
        var seen = Set<String>()
        var resolved = [OwnedSong]()
        for id in candidates {
            guard seen.insert(id).inserted else { continue }
            if let song = lookup[id] {
                resolved.append(song)
            } else if id.utf8.count == 64 {
                resolved.append(OwnedSong(id: id, title: "", artist: "", album: "", ext: "flac"))
            }
            if resolved.count == 4 { break }
        }
        return resolved
    }

    var body: some View {
        let songs = coverSongs
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Group {
            if songs.count >= 4 {
                let tileSide = (side - 1) / 2
                VStack(spacing: 1) {
                    HStack(spacing: 1) {
                        PlaylistArtworkTile(song: songs[0], client: client)
                            .frame(width: tileSide, height: tileSide)
                        PlaylistArtworkTile(song: songs[1], client: client)
                            .frame(width: tileSide, height: tileSide)
                    }
                    HStack(spacing: 1) {
                        PlaylistArtworkTile(song: songs[2], client: client)
                            .frame(width: tileSide, height: tileSide)
                        PlaylistArtworkTile(song: songs[3], client: client)
                            .frame(width: tileSide, height: tileSide)
                    }
                }
                .background(Color.black.opacity(0.45))
            } else if let first = songs.first {
                PlaylistArtworkTile(song: first, client: client)
                    .frame(width: side, height: side)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.16, green: 0.16, blue: 0.23), Color(red: 0.09, green: 0.09, blue: 0.14)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [champagne.opacity(0.16), .clear],
                        center: .topLeading,
                        startRadius: 2,
                        endRadius: side * 0.85
                    )
                    Image(systemName: "music.note.list")
                        .font(.system(size: side * 0.36, weight: .light))
                        .foregroundStyle(champagne.opacity(0.84))
                }
                .frame(width: side, height: side)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.24), .white.opacity(0.08)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        )
        .shadow(color: .black.opacity(0.26), radius: 5, y: 2)
    }
}

// MARK: - B2 Liquid Glass Playlist Sheets

private struct NewPlaylistSheet: View {
    @ObservedObject var model: AudioModel
    let initialTrackIds: [String]
    let subtitle: String?
    let onCreated: (SyncedPlaylist) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var submitting = false
    @FocusState private var nameFocused: Bool

    private var canSubmit: Bool {
        !submitting && MacPlaylistClient.validName(name) != nil
    }

    private func submit() {
        guard canSubmit, let clean = MacPlaylistClient.validName(name) else { return }
        submitting = true
        Task {
            let created = await model.createPlaylist(name: clean, trackIds: initialTrackIds)
            submitting = false
            if let created {
                onCreated(created)
                dismiss()
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(champagne)
                VStack(alignment: .leading, spacing: 2) {
                    Text("New Playlist")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(silver)
                    }
                }
                Spacer()
            }

            TextField("Playlist name", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused($nameFocused)
                .onSubmit(submit)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(champagne.opacity(nameFocused ? 0.50 : 0.16), lineWidth: 0.85)
                )

            if !model.deck.playlistNotice.isEmpty {
                Text(model.deck.playlistNotice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(champagne)
                    .lineLimit(2)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(Press())
                    .keyboardShortcut(.cancelAction)
                Button(submitting ? "Creating…" : "Create", action: submit)
                    .buttonStyle(Press(bright: true))
                    .disabled(!canSubmit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 348)
        .obsidian()
        .onAppear {
            model.clearPlaylistNotice()
            nameFocused = true
        }
    }
}

private struct RenamePlaylistSheet: View {
    @ObservedObject var model: AudioModel
    let playlistID: String
    let currentName: String

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var submitting = false
    @FocusState private var nameFocused: Bool

    private var canSubmit: Bool {
        guard !submitting, let clean = MacPlaylistClient.validName(name) else { return false }
        return clean != currentName
    }

    private func submit() {
        guard canSubmit, let clean = MacPlaylistClient.validName(name) else { return }
        submitting = true
        Task {
            let updated = await model.renamePlaylist(playlistID, name: clean)
            submitting = false
            if updated != nil { dismiss() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Playlist")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.96))

            TextField("Playlist name", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused($nameFocused)
                .onSubmit(submit)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(champagne.opacity(nameFocused ? 0.50 : 0.16), lineWidth: 0.85)
                )

            if !model.deck.playlistNotice.isEmpty {
                Text(model.deck.playlistNotice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(champagne)
                    .lineLimit(2)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(Press())
                    .keyboardShortcut(.cancelAction)
                Button(submitting ? "Saving…" : "Save", action: submit)
                    .buttonStyle(Press(bright: true))
                    .disabled(!canSubmit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 348)
        .obsidian()
        .onAppear {
            model.clearPlaylistNotice()
            name = currentName
            nameFocused = true
        }
    }
}

private struct AddToPlaylistSheet: View {
    @ObservedObject var model: AudioModel
    let title: String
    let trackIds: [String]

    @Environment(\.dismiss) private var dismiss
    @State private var creatingNew = false
    @State private var newName = ""
    @State private var working = false
    @FocusState private var nameFocused: Bool

    private var deck: Playback { model.deck }

    private var subtitle: String {
        trackIds.count == 1 ? title : "\(title) · \(trackIds.count) tracks"
    }

    private func createAndAdd() {
        guard !working, let clean = MacPlaylistClient.validName(newName) else { return }
        working = true
        Task {
            let created = await model.createPlaylist(name: clean, trackIds: trackIds)
            working = false
            if created != nil { dismiss() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add to Playlist")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(silver)
                        .lineLimit(1)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(silver)
                        .frame(width: 26, height: 26)
                        .glassCircle()
                }
                .buttonStyle(GlassIconPress())
                .keyboardShortcut(.cancelAction)
            }

            if deck.playlistsUnsupported {
                Text("Update AEQ Library Server to sync playlists.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(silver)
                    .padding(.vertical, 16)
            } else {
                if creatingNew {
                    HStack(spacing: 8) {
                        TextField("New playlist name", text: $newName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .focused($nameFocused)
                            .onSubmit(createAndAdd)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(champagne.opacity(0.45), lineWidth: 0.8)
                            )
                        Button("Create", action: createAndAdd)
                            .buttonStyle(Press(bright: true))
                            .disabled(working || MacPlaylistClient.validName(newName) == nil)
                    }
                } else {
                    Button {
                        creatingNew = true
                        nameFocused = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(champagne)
                                .frame(width: 36, height: 36)
                                .background(champagne.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(champagne.opacity(0.32), lineWidth: 0.75)
                                )
                            Text("New Playlist…")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(champagne)
                            Spacer()
                        }
                        .padding(6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowHoverPress())
                    .disabled(working || deck.playlistClient == nil)
                }

                if !deck.playlists.isEmpty {
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            ForEach(deck.playlists) { playlist in
                                Button {
                                    guard !working else { return }
                                    working = true
                                    Task {
                                        let updated = await model.addTracksToPlaylist(playlist.id, trackIds: trackIds)
                                        working = false
                                        if updated != nil { dismiss() }
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        PlaylistMosaicArtwork(
                                            playlist: playlist,
                                            catalog: deck.catalog,
                                            client: deck.client,
                                            side: 36,
                                            cornerRadius: 8
                                        )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.name)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.94))
                                                .lineLimit(1)
                                            Text("\(playlist.trackCount) " + (playlist.trackCount == 1 ? "track" : "tracks"))
                                                .font(.system(size: 11).monospacedDigit())
                                                .foregroundStyle(silver)
                                        }
                                        Spacer()
                                        Image(systemName: "plus.circle")
                                            .font(.system(size: 14))
                                            .foregroundStyle(champagne.opacity(0.86))
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(RowHoverPress())
                                .disabled(working)
                            }
                        }
                    }
                    .frame(maxHeight: 236)
                }
            }
            if !deck.playlistNotice.isEmpty {
                Text(deck.playlistNotice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(champagne)
                    .lineLimit(2)
            }
        }
        .padding(18)
        .frame(width: 348)
        .obsidian()
        .task {
            model.clearPlaylistNotice()
            if deck.playlists.isEmpty && deck.playlistClient != nil && !deck.playlistsUnsupported {
                await model.refreshPlaylists(silent: true)
            }
        }
    }
}

private struct AddTracksToPlaylistSheet: View {
    @ObservedObject var model: AudioModel
    let playlist: SyncedPlaylist

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedIds = [String]()
    @State private var working = false

    private var deck: Playback { model.deck }
    private var existingIDs: Set<String> { Set(playlist.trackIds) }

    private var filteredEntries: [QueueEntry] {
        deck.catalog.filter { entry in
            guard entry.song != nil else { return false }
            if query.isEmpty { return true }
            return [entry.title, entry.artist, entry.song?.album ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func toggle(_ trackID: String) {
        if let idx = selectedIds.firstIndex(of: trackID) {
            selectedIds.remove(at: idx)
        } else {
            selectedIds.append(trackID)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Tracks")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                    Text("to \(playlist.name)")
                        .font(.system(size: 12))
                        .foregroundStyle(silver)
                        .lineLimit(1)
                }
                Spacer()
                if !selectedIds.isEmpty {
                    Text("\(selectedIds.count) selected")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(champagne)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .glassPill(active: true)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(silver)
                TextField("Filter library tracks", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(silver)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.black.opacity(0.26), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
            )

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(filteredEntries) { entry in
                        if let song = entry.song {
                            let picked = selectedIds.contains(song.id)
                            let alreadyIn = existingIDs.contains(song.id)
                            Button { toggle(song.id) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 15))
                                        .foregroundStyle(picked ? champagne : silver.opacity(0.55))
                                    CatalogCover(song: song, client: deck.client, side: 34)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.94))
                                            .lineLimit(1)
                                        Text(entry.artist)
                                            .font(.system(size: 11))
                                            .foregroundStyle(silver)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if alreadyIn {
                                        Text("In playlist")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(silver.opacity(0.85))
                                            .padding(.horizontal, 7)
                                            .frame(height: 20)
                                            .glassPill()
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(picked ? champagne.opacity(0.10) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowHoverPress())
                        }
                    }
                }
            }
            .frame(height: 272)

            if !deck.playlistNotice.isEmpty {
                Text(deck.playlistNotice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(champagne)
                    .lineLimit(2)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(Press())
                    .keyboardShortcut(.cancelAction)
                Button(working ? "Adding…" : (selectedIds.isEmpty ? "Add" : "Add \(selectedIds.count)")) {
                    guard !working, !selectedIds.isEmpty else { return }
                    working = true
                    Task {
                        let updated = await model.addTracksToPlaylist(playlist.id, trackIds: selectedIds)
                        working = false
                        if updated != nil { dismiss() }
                    }
                }
                .buttonStyle(Press(bright: true))
                .disabled(working || selectedIds.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 404)
        .obsidian()
        .onAppear { model.clearPlaylistNotice() }
    }
}

// MARK: - Library Connection & Track Gain Settings Popover

struct LibrarySettingsPopover: View {
    @ObservedObject var model: AudioModel
    @Binding var presented: Bool
    @State private var address = "http://127.0.0.1:47832"
    @State private var token = ""
    @State private var remember = true

    private var deck: Playback { model.deck }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Library Settings").font(.title3.bold())
            TextField("HTTPS or localhost URL", text: $address)
                .onChange(of: address) {
                    address = LibraryLogin.trim(address)
                    token = ""
                }
            SecureField("Bearer token", text: $token)
                .onChange(of: token) { token = LibraryLogin.trim(token) }
            Toggle("Remember in Keychain", isOn: $remember)
            HStack {
                Button("Connect") {
                    model.connectLibrary(address, token, remember: remember)
                    token = ""
                }
                Button("Use saved") {
                    let saved = model.libraryLogin.read(interactive: true)
                    if let pair = saved.pair {
                        model.connectLibrary(pair.0, pair.1, remember: false)
                    } else {
                        deck.notice = saved.inaccessible ? "Keychain access denied. Connect again." : "No saved login available"
                    }
                }
                Button("Forget") {
                    model.pauseLibraryRestore()
                    deck.notice = model.libraryLogin.forget() ? "Login removed" : "Keychain unavailable"
                }
            }
            if let detail = deck.record, let index = deck.index {
                Divider().overlay(.white.opacity(0.1))
                Text(String(format: "Peak %.1f dBTP · Gain %+.2f dB",
                            roundedDB(detail.analysis.truePeak, threshold: 0.05),
                            roundedDB(deck.gain)))
                    .font(.callout.monospacedDigit())
                Slider(value: Binding(get: { deck.gain }, set: model.adjustGain), in: -24...0, step: 0.25)
                    .tint(champagne)
                    .accessibilityLabel("Track gain")
                Button("Reload track settings") {
                    model.chooseTrack(index, play: false, order: model.deck.plan)
                    presented = false
                }
                .disabled(model.unsavedTrack)
            }
            if deck.client != nil {
                Button("Disconnect") {
                    model.disconnectLibrary()
                    presented = false
                }
            }
            Text(deck.connecting ? "Connecting…" : deck.notice)
                .font(.caption)
                .foregroundStyle(silver)
        }
        .buttonStyle(.bordered)
        .padding(20)
        .frame(width: 360)
        .obsidian()
        .disabled(deck.connecting)
        .onChange(of: deck.connecting) {
            if !deck.connecting && deck.client != nil { presented = false }
        }
        .onDisappear { token = "" }
    }
}

extension AudioModel {
    func pickMusic() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.allowedContentTypes = [.folder] + LibraryImport.extensions.compactMap { UTType(filenameExtension: $0) }
        picker.begin { if $0 == .OK { self.importTracks(picker.urls) } }
    }
}
