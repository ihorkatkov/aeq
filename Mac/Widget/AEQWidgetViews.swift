import AppIntents
import AppKit
import SwiftUI
import WidgetKit

// MARK: - B2 Dark Liquid Glass Palette (Widget-scoped to avoid symbol clashes in host target)

private enum WidgetPalette {
    static let champagne = Color(red: 0.953, green: 0.875, blue: 0.757)      // #F3DFC1
    static let champagneDeep = Color(red: 0.914, green: 0.812, blue: 0.651)  // #E9CFA6
    static let champagneWarm = Color(red: 0.77, green: 0.67, blue: 0.55)
    static let ivory = Color(red: 0.965, green: 0.945, blue: 0.918)          // #F6F1EA
    static let silver = Color(red: 0.77, green: 0.77, blue: 0.82)
    static let ink = Color(red: 0.08, green: 0.08, blue: 0.10)
    static let obsidianTop = Color(red: 0.114, green: 0.165, blue: 0.239)     // #1D2A3D
    static let obsidianBottom = Color(red: 0.094, green: 0.141, blue: 0.208)  // #182435
}

struct WidgetArtworkImages {
    let hero: NSImage?
    let rows: [String: NSImage]

    static let empty = WidgetArtworkImages(hero: nil, rows: [:])
}

struct AEQWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let artwork: WidgetArtworkImages
}

// MARK: - B2 Dark Liquid Glass Container Background

struct AEQWidgetBackground: View {
    let snapshot: WidgetSnapshot
    var renderingModeOverride: WidgetRenderingMode? = nil
    @Environment(\.widgetRenderingMode) private var envRenderingMode

    private var effectiveMode: WidgetRenderingMode { renderingModeOverride ?? envRenderingMode }
    private var isFullColor: Bool { effectiveMode == .fullColor }

    var body: some View {
        if isFullColor {
            let ul = Color(red: snapshot.aura.upperR, green: snapshot.aura.upperG, blue: snapshot.aura.upperB)
            let lr = Color(red: snapshot.aura.lowerR, green: snapshot.aura.lowerG, blue: snapshot.aura.lowerB)
            ZStack {
                LinearGradient(
                    colors: [WidgetPalette.obsidianTop, WidgetPalette.obsidianBottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Cool upper-left & restrained lower-right album-art ambient glow
                RadialGradient(
                    stops: [
                        .init(color: ul.opacity(0.20), location: 0.0),
                        .init(color: ul.opacity(0.07), location: 0.45),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: UnitPoint(x: 0.14, y: 0.16),
                    startRadius: 4,
                    endRadius: 200
                )

                RadialGradient(
                    stops: [
                        .init(color: lr.opacity(0.032), location: 0.0),
                        .init(color: lr.opacity(0.012), location: 0.44),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: UnitPoint(x: 0.88, y: 0.84),
                    startRadius: 4,
                    endRadius: 170
                )

                // Subtle top specular liquid-glass sheen
                LinearGradient(
                    colors: [Color.white.opacity(0.07), Color.white.opacity(0.012), Color.clear],
                    startPoint: .top,
                    endPoint: .center
                )

                // Production 1px top specular rim inside ContainerRelativeShape
                ContainerRelativeShape()
                    .inset(by: 0.5)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.25), Color.white.opacity(0.085), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
            }
        } else {
            // macOS desktop vibrant/monochrome/tinted glass adapts natively
            Color.clear
        }
    }
}

// MARK: - Shared Widget Components

private struct WidgetAlbumArt: View {
    let image: NSImage?
    let side: CGFloat
    let cornerRadius: CGFloat
    let aura: WidgetAuraRGB
    let isFullColor: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let image {
                if #available(macOS 15.0, *) {
                    Image(nsImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.accentedDesaturated)
                        .saturation(isFullColor ? 1.0 : 0.0)
                        .scaledToFill()
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .saturation(isFullColor ? 1.0 : 0.0)
                        .scaledToFill()
                }
            } else {
                ZStack {
                    LinearGradient(
                        colors: isFullColor
                            ? [Color(red: 0.17, green: 0.21, blue: 0.30), Color(red: 0.10, green: 0.13, blue: 0.20)]
                            : [Color.primary.opacity(0.16), Color.primary.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "waveform")
                        .font(.system(size: side * 0.36, weight: .light))
                        .foregroundStyle(isFullColor ? WidgetPalette.champagne : Color.primary.opacity(0.8))
                        .widgetAccentable()
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(isFullColor ? 0.26 : 0.22),
                        Color.white.opacity(isFullColor ? 0.08 : 0.06)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.85
            )
        )
        .shadow(
            color: isFullColor
                ? Color(red: aura.lowerR, green: aura.lowerG, blue: aura.lowerB).opacity(0.18)
                : .clear,
            radius: 8,
            y: 2.5
        )
        .shadow(color: isFullColor ? Color.black.opacity(0.32) : .clear, radius: 5, y: 2.5)
    }
}

private struct WidgetWaveformBars: View {
    let active: Bool
    let isFullColor: Bool
    private let profile: [CGFloat] = [
        0.26, 0.52, 0.34, 0.78, 0.96, 0.58, 0.38, 0.88,
        0.66, 0.44, 0.80, 0.60, 0.36, 0.68, 0.42, 0.24
    ]

    var body: some View {
        HStack(alignment: .center, spacing: 2.0) {
            ForEach(profile.indices, id: \.self) { index in
                let scale: CGFloat = active ? 1.0 : 0.32
                let h = max(2.0, 10.0 * profile[index] * scale)
                Capsule(style: .circular)
                    .fill(
                        active
                            ? (isFullColor ? Color.white.opacity(0.56) : Color.primary.opacity(0.62))
                            : (isFullColor ? Color.white.opacity(0.22) : Color.primary.opacity(0.26))
                    )
                    .frame(width: 1.6, height: h)
            }
        }
        .frame(height: 10, alignment: .leading)
        .accessibilityHidden(true)
    }
}

private struct WidgetEqualizerGlyph: View {
    let isFullColor: Bool
    private let heights: [CGFloat] = [0.46, 0.92, 0.64, 0.80]

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(heights.indices, id: \.self) { i in
                Capsule(style: .circular)
                    .fill(isFullColor ? WidgetPalette.champagne : Color.primary)
                    .frame(width: 2.2, height: max(3.5, 12 * heights[i]))
                    .widgetAccentable()
            }
        }
        .frame(width: 15, height: 12, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

private struct WidgetOnSwitch: View {
    let isOn: Bool
    let compact: Bool
    let isFullColor: Bool

    private var width: CGFloat { compact ? 52 : 58 }
    private var height: CGFloat { compact ? 24 : 26 }
    private var knob: CGFloat { compact ? 18 : 20 }

    var body: some View {
        Button(intent: ToggleEnhancementIntent(desiredEnabled: !isOn)) {
            ZStack {
                Capsule(style: .circular)
                    .fill(
                        isOn
                            ? (isFullColor
                                ? AnyShapeStyle(LinearGradient(
                                    colors: [WidgetPalette.champagneWarm, WidgetPalette.champagneDeep, WidgetPalette.champagne],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ))
                                : AnyShapeStyle(Color.primary.opacity(0.24)))
                            : AnyShapeStyle(Color.white.opacity(isFullColor ? 0.10 : 0.08))
                    )
                    .frame(width: width, height: height)
                    .overlay(
                        Capsule(style: .circular)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        isOn ? Color.white.opacity(isFullColor ? 0.56 : 0.36) : Color.white.opacity(0.22),
                                        isOn ? WidgetPalette.champagne.opacity(isFullColor ? 0.30 : 0.18) : Color.white.opacity(0.08)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.85
                            )
                    )
                    .shadow(color: isOn && isFullColor ? WidgetPalette.champagne.opacity(0.16) : .clear, radius: 6, y: 1)
                    .widgetAccentable(isOn)

                HStack(spacing: 0) {
                    if isOn {
                        Text("On")
                            .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                            .foregroundStyle(isFullColor ? WidgetPalette.ink.opacity(0.92) : Color.primary)
                            .padding(.leading, compact ? 9 : 10.5)
                        Spacer(minLength: 0)
                        Circle()
                            .fill(
                                isFullColor
                                    ? AnyShapeStyle(LinearGradient(colors: [.white, WidgetPalette.ivory], startPoint: .top, endPoint: .bottom))
                                    : AnyShapeStyle(Color.primary)
                            )
                            .frame(width: knob, height: knob)
                            .shadow(color: isFullColor ? Color.black.opacity(0.24) : .clear, radius: 2.5, y: 1)
                            .padding(.trailing, 3)
                            .widgetAccentable()
                    } else {
                        Circle()
                            .fill(isFullColor ? Color.white.opacity(0.76) : Color.primary.opacity(0.65))
                            .frame(width: knob, height: knob)
                            .shadow(color: isFullColor ? Color.black.opacity(0.26) : .clear, radius: 2.5, y: 1)
                            .padding(.leading, 3)
                        Spacer(minLength: 0)
                        Text("Off")
                            .font(.system(size: compact ? 10 : 11, weight: .medium))
                            .foregroundStyle(isFullColor ? Color.white.opacity(0.76) : Color.primary.opacity(0.72))
                            .padding(.trailing, compact ? 8 : 9.5)
                    }
                }
                .frame(width: width, height: height)
            }
            .frame(width: width, height: height)
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("AEQ Enhancement")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// Borderless passive preset indicator for Small widget (only On and Play look tappable).
private struct WidgetPresetLabel: View {
    let name: String
    let isFullColor: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "headphones")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isFullColor ? WidgetPalette.champagne.opacity(0.88) : Color.primary.opacity(0.84))
                .widgetAccentable()
            Text(name)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(isFullColor ? WidgetPalette.silver.opacity(0.92) : Color.primary.opacity(0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.80)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Headphone preset \(name)")
    }
}

/// Interactive headphone preset pill for Medium & Large widgets (cycles Flat / Clarity / Deep / AirPods Pro / Sony WH).
private struct WidgetPresetPill: View {
    let name: String
    let enabled: Bool
    let isFullColor: Bool

    var body: some View {
        Button(intent: CyclePresetIntent()) {
            HStack(spacing: 5) {
                Image(systemName: "headphones")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isFullColor ? WidgetPalette.champagne.opacity(0.92) : Color.primary.opacity(0.85))
                    .widgetAccentable()
                Text(name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isFullColor ? WidgetPalette.silver : Color.primary.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(
                Capsule(style: .circular)
                    .fill(isFullColor ? Color.white.opacity(0.072) : Color.primary.opacity(0.10))
            )
            .overlay(
                Capsule(style: .circular)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(isFullColor ? 0.22 : 0.18), Color.white.opacity(0.07)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            )
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("Headphone preset \(name)")
        .accessibilityHint("Switch to next headphone preset")
    }
}

private struct WidgetPlayButton: View {
    let isPlaying: Bool
    let diameter: CGFloat
    let enabled: Bool
    let isFullColor: Bool

    var body: some View {
        Button(intent: TogglePlaybackIntent(desiredPlaying: !isPlaying)) {
            ZStack {
                Circle()
                    .fill(
                        isFullColor
                            ? AnyShapeStyle(LinearGradient(
                                colors: [WidgetPalette.ivory, WidgetPalette.champagne.opacity(0.94)],
                                startPoint: .top,
                                endPoint: .bottom
                            ))
                            : AnyShapeStyle(Color.primary.opacity(0.22))
                    )
                    .frame(width: diameter, height: diameter)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                Color.white.opacity(isFullColor ? 0.72 : 0.36),
                                lineWidth: 0.85
                            )
                    )
                    .background {
                        if isFullColor {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        stops: [
                                            .init(color: WidgetPalette.champagne.opacity(isPlaying ? 0.32 : 0.20), location: 0.38),
                                            .init(color: WidgetPalette.champagne.opacity(isPlaying ? 0.12 : 0.07), location: 0.70),
                                            .init(color: .clear, location: 1.0)
                                        ],
                                        center: .center,
                                        startRadius: 2,
                                        endRadius: diameter * 0.78
                                    )
                                )
                                .frame(width: diameter * 1.56, height: diameter * 1.56)
                                .allowsHitTesting(false)
                        }
                    }
                    .shadow(color: isFullColor ? WidgetPalette.champagne.opacity(isPlaying ? 0.26 : 0.16) : .clear, radius: 9, y: 2)
                    .shadow(color: isFullColor ? Color.black.opacity(0.30) : .clear, radius: 4.5, y: 2)
                    .widgetAccentable()

                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: diameter * 0.37, weight: .bold))
                    .foregroundStyle(isFullColor ? WidgetPalette.ink : Color.primary)
                    .offset(x: isPlaying ? 0 : 1.0)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

private struct WidgetTransportCluster: View {
    let snapshot: WidgetSnapshot
    let playSize: CGFloat
    let skipSize: CGFloat
    let isFullColor: Bool

    private func skipButton<I: AppIntent>(intent: I, symbol: String, enabled: Bool, label: String) -> some View {
        Button(intent: intent) {
            Image(systemName: symbol)
                .font(.system(size: skipSize * 0.40, weight: .semibold))
                .foregroundStyle(isFullColor ? Color.white.opacity(0.90) : Color.primary.opacity(0.90))
                .frame(width: skipSize, height: skipSize)
                .background(Circle().fill(isFullColor ? Color.white.opacity(0.085) : Color.primary.opacity(0.10)))
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(isFullColor ? 0.24 : 0.20), Color.white.opacity(0.08)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    var body: some View {
        HStack(spacing: 5) {
            skipButton(intent: PreviousTrackIntent(), symbol: "backward.end.fill", enabled: snapshot.canSkipBack, label: "Previous track")

            WidgetPlayButton(
                isPlaying: snapshot.isPlaying,
                diameter: playSize,
                enabled: snapshot.canTogglePlay || !snapshot.appRunning,
                isFullColor: isFullColor
            )

            skipButton(intent: NextTrackIntent(), symbol: "forward.end.fill", enabled: snapshot.canSkipForward, label: "Next track")
        }
        .fixedSize()
    }
}

// MARK: - Main Widget Content View (Small, Medium, Large)

struct AEQNowPlayingWidgetView: View {
    let entry: AEQWidgetEntry
    var familyOverride: WidgetFamily? = nil
    var renderingModeOverride: WidgetRenderingMode? = nil

    @Environment(\.widgetFamily) private var envFamily
    @Environment(\.widgetRenderingMode) private var envRenderingMode

    private var family: WidgetFamily { familyOverride ?? envFamily }
    private var renderingMode: WidgetRenderingMode { renderingModeOverride ?? envRenderingMode }
    private var isFullColor: Bool { renderingMode == .fullColor }
    private var snapshot: WidgetSnapshot { entry.snapshot }

    var body: some View {
        Group {
            if isFullColor {
                contentBody
                    .environment(\.colorScheme, .dark)
            } else {
                contentBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(AEQWidgetConstants.openAppURL)
    }

    @ViewBuilder
    private var contentBody: some View {
        switch family {
        case .systemSmall:
            smallLayout
        case .systemLarge:
            largeLayout
        default:
            mediumLayout
        }
    }

    // MARK: - systemSmall (Exact worst-case 158x158 -> 170x170; strict 14pt padding on all sides)

    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                WidgetAlbumArt(
                    image: entry.artwork.hero,
                    side: 48,
                    cornerRadius: 11,
                    aura: snapshot.aura,
                    isFullColor: isFullColor
                )
                Spacer(minLength: 4)
                WidgetOnSwitch(isOn: snapshot.enhanced, compact: true, isFullColor: isFullColor)
            }
            .frame(height: 48, alignment: .top)

            Spacer(minLength: 6)

            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isFullColor ? Color.white.opacity(0.96) : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(snapshot.artist)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(isFullColor ? WidgetPalette.silver : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 6)

            HStack(alignment: .center, spacing: 6) {
                WidgetPresetLabel(name: snapshot.presetName, isFullColor: isFullColor)
                Spacer(minLength: 4)
                WidgetPlayButton(
                    isPlaying: snapshot.isPlaying,
                    diameter: 32,
                    enabled: snapshot.canTogglePlay || !snapshot.appRunning,
                    isFullColor: isFullColor
                )
            }
            .frame(height: 32)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - systemMedium (Exact worst-case 338x158 -> 364x170; strict 16pt padding on all sides)

    private var nextTrackTitle: String? {
        guard snapshot.inLibrary, snapshot.trackId != nil else { return nil }
        return snapshot.upNext.first(where: { !$0.isCurrent && !$0.isPlaylist && $0.id != snapshot.trackId })?.title
    }

    /// Strict 1-line title + 1-line artist + subtle waveform so header height is 100% constant
    /// regardless of track title length and never overflows the real macOS WidgetKit frame.
    @ViewBuilder
    private func headerTrackMeta(titleSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(snapshot.title)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(isFullColor ? Color.white.opacity(0.97) : Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(snapshot.artist)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(isFullColor ? WidgetPalette.silver : Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            WidgetWaveformBars(active: snapshot.isProcessing, isFullColor: isFullColor)
                .padding(.top, 2)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var mediumLayout: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                WidgetAlbumArt(
                    image: entry.artwork.hero,
                    side: 56,
                    cornerRadius: 12,
                    aura: snapshot.aura,
                    isFullColor: isFullColor
                )

                headerTrackMeta(titleSize: 14.5)

                WidgetTransportCluster(
                    snapshot: snapshot,
                    playSize: 38,
                    skipSize: 26,
                    isFullColor: isFullColor
                )
            }
            .frame(height: 56)

            Spacer(minLength: 8)

            Rectangle()
                .fill(Color.white.opacity(isFullColor ? 0.09 : 0.14))
                .frame(height: 0.75)

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                WidgetPresetPill(name: snapshot.presetName, enabled: snapshot.appRunning, isFullColor: isFullColor)
                WidgetOnSwitch(isOn: snapshot.enhanced, compact: false, isFullColor: isFullColor)
                Spacer(minLength: 6)
                if let next = nextTrackTitle {
                    HStack(spacing: 4) {
                        Text("Next")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isFullColor ? WidgetPalette.champagne.opacity(0.88) : Color.secondary)
                            .widgetAccentable()
                        Text(next)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(isFullColor ? WidgetPalette.silver : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: 136, alignment: .trailing)
                }
            }
            .frame(height: 26)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - systemLarge (Exact worst-case 338x354 -> 364x376; strict 16pt padding, airy borderless 3-row Queue)

    private var largeLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Hero Now Playing Header (guaranteed 52pt fixed height)
            HStack(alignment: .center, spacing: 10) {
                WidgetAlbumArt(
                    image: entry.artwork.hero,
                    side: 52,
                    cornerRadius: 11,
                    aura: snapshot.aura,
                    isFullColor: isFullColor
                )

                headerTrackMeta(titleSize: 14.5)

                WidgetTransportCluster(
                    snapshot: snapshot,
                    playSize: 38,
                    skipSize: 26,
                    isFullColor: isFullColor
                )
            }
            .frame(height: 52)

            // Calm Utility Bar (Headphone preset pill + warm champagne On/Off switch; tapping widget opens AEQ)
            HStack(spacing: 8) {
                WidgetPresetPill(name: snapshot.presetName, enabled: snapshot.appRunning, isFullColor: isFullColor)
                WidgetOnSwitch(isOn: snapshot.enhanced, compact: false, isFullColor: isFullColor)
                Spacer(minLength: 4)
            }
            .frame(height: 26)
            .padding(.top, 12)

            // Hairline Liquid Glass Divider (no heavy nested inner border box!)
            Rectangle()
                .fill(Color.white.opacity(isFullColor ? 0.09 : 0.14))
                .frame(height: 0.75)
                .padding(.vertical, 14)

            // Airy Borderless Queue / Playlists Section (3 spacious breathable rows)
            HStack(spacing: 6) {
                Text(snapshot.sectionTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isFullColor ? Color.white.opacity(0.84) : Color.primary.opacity(0.88))
                    .lineLimit(1)
                Spacer()
                if snapshot.totalItemCount > 0 {
                    let isPlaylists = snapshot.upNext.first?.isPlaylist == true
                    let plural = isPlaylists ? "playlists" : "tracks"
                    let singular = isPlaylists ? "playlist" : "track"
                    Text("\(snapshot.totalItemCount) \(snapshot.totalItemCount == 1 ? singular : plural)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isFullColor ? WidgetPalette.silver.opacity(0.74) : Color.secondary)
                        .fixedSize()
                }
            }
            .frame(height: 16)
            .padding(.horizontal, 8)
            .padding(.bottom, 8)

            if snapshot.upNext.isEmpty {
                Spacer(minLength: 8)
                HStack {
                    Spacer()
                    VStack(spacing: 6) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 18, weight: .light))
                            .foregroundStyle(isFullColor ? WidgetPalette.champagne.opacity(0.8) : Color.secondary)
                            .widgetAccentable()
                        Text("Tap to open your AEQ library")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isFullColor ? WidgetPalette.silver : Color.secondary)
                    }
                    Spacer()
                }
                Spacer(minLength: 8)
            } else {
                VStack(spacing: 7) {
                    ForEach(Array(snapshot.upNext.prefix(3))) { item in
                        upNextRow(item)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func upNextRow(_ item: WidgetUpNextItem) -> some View {
        let rowContent = HStack(spacing: 10) {
            WidgetAlbumArt(
                image: item.artworkFile.flatMap { entry.artwork.rows[$0] } ?? (item.isCurrent ? entry.artwork.hero : nil),
                side: 36,
                cornerRadius: 8,
                aura: snapshot.aura,
                isFullColor: isFullColor
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13, weight: item.isCurrent ? .semibold : .medium))
                    .foregroundStyle(isFullColor ? Color.white.opacity(item.isCurrent ? 0.98 : 0.90) : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(item.artist)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(isFullColor ? WidgetPalette.silver.opacity(0.86) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if item.isCurrent && item.isPlaying {
                WidgetEqualizerGlyph(isFullColor: isFullColor)
            } else if item.isCurrent {
                Image(systemName: "pause.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isFullColor ? WidgetPalette.champagne.opacity(0.72) : Color.secondary)
                    .widgetAccentable()
                    .accessibilityHidden(true)
            }

            if !item.durationText.isEmpty {
                Text(item.durationText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(isFullColor ? WidgetPalette.silver.opacity(0.78) : Color.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: 48)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(
                    item.isCurrent
                        ? (isFullColor ? Color.white.opacity(0.088) : Color.primary.opacity(0.12))
                        : Color.clear
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    item.isCurrent ? Color.white.opacity(isFullColor ? 0.13 : 0.16) : Color.clear,
                    lineWidth: 0.75
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

        let accessibilityActionLabel: String = {
            if item.isPlaylist { return "Play playlist \(item.title)" }
            if item.isCurrent && item.isPlaying { return "Pause \(item.title) by \(item.artist)" }
            return "Play \(item.title) by \(item.artist)"
        }()

        if item.isPlaylist {
            Button(intent: PlayPlaylistIntent(playlistId: item.id)) {
                rowContent
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityActionLabel)
        } else if item.isCurrent && item.isPlaying {
            Button(intent: TogglePlaybackIntent(desiredPlaying: false)) {
                rowContent
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityActionLabel)
        } else {
            Button(intent: PlayTrackIntent(trackId: item.id)) {
                rowContent
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityActionLabel)
        }
    }
}
