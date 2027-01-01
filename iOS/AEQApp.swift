import SwiftUI
import AVKit
import UniformTypeIdentifiers
import Foundation
import UIKit

@main
@MainActor
struct AEQApp: App {
    var body: some Scene {
        WindowGroup {
            Mobile().preferredColorScheme(.dark)
        }
    }
}

// MARK: - B2 Cinema Stage Liquid Glass Design System

enum B2 {
    static let champagne = Color(red: 0.953, green: 0.875, blue: 0.757)       // #F3DFC1
    static let champagneDeep = Color(red: 0.914, green: 0.812, blue: 0.651)   // #E9CFA6
    static let champagneWarm = Color(red: 0.808, green: 0.671, blue: 0.486)   // #CEAB7C
    static let ivory = Color(red: 0.988, green: 0.961, blue: 0.918)           // #FCF5EA
    static let ink = Color(red: 0.095, green: 0.090, blue: 0.115)             // Crisp dark ink on ivory/champagne
    static let obsidian = Color(red: 0.070, green: 0.076, blue: 0.110)        // Deep slate-indigo glass base
    static let solidSurface = Color(red: 0.132, green: 0.138, blue: 0.180)    // Reduce-Transparency solid fallback
    static let muted = Color(red: 0.77, green: 0.78, blue: 0.83)              // WCAG AA+ secondary text
    static let subdued = Color(red: 0.67, green: 0.69, blue: 0.75)            // WCAG AA+ (>7:1) timestamps & axis labels
    static let caution = Color(red: 0.98, green: 0.72, blue: 0.44)

    static func specularRim(bright: Bool = false, warm: Bool = false, highContrast: Bool = false) -> LinearGradient {
        let boost = highContrast ? 0.22 : 0.0
        let topColor = warm ? B2.champagne.opacity(min(1, (bright ? 0.48 : 0.34) + boost))
                            : Color.white.opacity(min(1, (bright ? 0.42 : 0.30) + boost))
        let midColor = Color.white.opacity(min(1, (bright ? 0.18 : 0.12) + boost * 0.6))
        let botColor = warm ? B2.champagneDeep.opacity(min(1, 0.18 + boost * 0.4))
                            : Color.white.opacity(min(1, (bright ? 0.18 : 0.12) + boost * 0.5))
        return LinearGradient(
            colors: [topColor, midColor, Color.white.opacity(0.05 + boost * 0.3), botColor],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static func durationLabel(for song: OwnedSong, fallback: Double? = nil) -> String? {
        if let fallback, fallback > 0 { return clock(fallback) }
        #if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--qa-b2"), let demo = B2DemoCatalog.duration(forTitle: song.title) {
            return clock(demo)
        }
        #endif
        return nil
    }

    static func qualityLabel(for ext: String) -> String {
        switch ext.lowercased() {
        case "flac": return "FLAC"
        case "alac": return "ALAC"
        case "wav": return "WAV"
        case "m4a": return "M4A"
        case "mp3": return "MP3"
        default: return ext.uppercased()
        }
    }

    static func clock(_ seconds: Double) -> String {
        let t = Int(max(0, seconds))
        return t < 3600
            ? String(format: "%d:%02d", t / 60, t % 60)
            : String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60)
    }
}

extension Reference {
    var compactPillName: String {
        switch self {
        case .airpods: return "AirPods"
        case .sony: return "Sony WH"
        case .clarity: return "Clarity"
        case .deep: return "Deep"
        case .flat: return "Flat"
        }
    }
}

// MARK: - Dynamic Artwork Aura Palette

struct B2AuraPalette: Equatable {
    let primary: Color
    let secondary: Color
    let highlight: Color

    static let midnight = B2AuraPalette(
        primary: Color(red: 0.22, green: 0.36, blue: 0.68),
        secondary: Color(red: 0.72, green: 0.46, blue: 0.26),
        highlight: Color(red: 0.44, green: 0.40, blue: 0.66)
    )

    static func from(cover: CGImage?, seed: String) -> B2AuraPalette {
        if let cover, let extracted = extract(from: cover) { return extracted }
        return seeded(seed)
    }

    private static func extract(from image: CGImage) -> B2AuraPalette? {
        let side = 8
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        var topR = 0.0, topG = 0.0, topB = 0.0, topW = 0.0
        var botR = 0.0, botG = 0.0, botB = 0.0, botW = 0.0
        for y in 0..<side {
            for x in 0..<side {
                let idx = (y * side + x) * 4
                let r = Double(bytes[idx]) / 255.0
                let g = Double(bytes[idx + 1]) / 255.0
                let b = Double(bytes[idx + 2]) / 255.0
                let mx = max(r, g, b), mn = min(r, g, b)
                let sat = mx > 0.001 ? (mx - mn) / mx : 0
                let weight = 0.22 + sat * 2.1 + mx * 0.35
                if y < side / 2 {
                    topR += r * weight; topG += g * weight; topB += b * weight; topW += weight
                } else {
                    botR += r * weight; botG += g * weight; botB += b * weight; botW += weight
                }
            }
        }
        guard topW > 0, botW > 0 else { return nil }
        func lift(_ r: Double, _ g: Double, _ b: Double) -> Color {
            let mx = max(r, g, b)
            // Keep rich chromatic saturation while preventing clipped white washout.
            let target = mx > 0.78 ? 0.78 / mx : (mx < 0.42 ? 0.48 / max(0.08, mx) : 1.0)
            return Color(red: min(0.84, max(0.10, r * target)),
                         green: min(0.78, max(0.10, g * target)),
                         blue: min(0.88, max(0.14, b * target)))
        }
        let primary = lift(topR / topW, topG / topW, topB / topW)
        let secondary = lift(botR / botW, botG / botW, botB / botW)
        let highlight = lift((topR / topW * 0.45 + botR / botW * 0.55),
                             (topG / topW * 0.45 + botG / botW * 0.55),
                             (topB / topW * 0.45 + botB / botW * 0.55))
        return B2AuraPalette(primary: primary, secondary: secondary, highlight: highlight)
    }

    static func seeded(_ seed: String) -> B2AuraPalette {
        let lower = seed.lowercased()
        if lower.contains("midnight") || lower.contains("horizon") { return .midnight }
        if lower.contains("analog") || lower.contains("tape") {
            return B2AuraPalette(
                primary: Color(red: 0.56, green: 0.40, blue: 0.24),
                secondary: Color(red: 0.30, green: 0.22, blue: 0.34),
                highlight: Color(red: 0.74, green: 0.56, blue: 0.36)
            )
        }
        if lower.contains("glass") || lower.contains("harmonic") || lower.contains("refraction") {
            return B2AuraPalette(
                primary: Color(red: 0.36, green: 0.46, blue: 0.76),
                secondary: Color(red: 0.60, green: 0.38, blue: 0.66),
                highlight: Color(red: 0.56, green: 0.68, blue: 0.86)
            )
        }
        if lower.contains("velvet") || lower.contains("nocturne") || lower.contains("after hours") {
            return B2AuraPalette(
                primary: Color(red: 0.48, green: 0.20, blue: 0.62),
                secondary: Color(red: 0.68, green: 0.26, blue: 0.46),
                highlight: Color(red: 0.56, green: 0.34, blue: 0.78)
            )
        }
        if lower.contains("studio") || lower.contains("master") || lower.contains("session") {
            return B2AuraPalette(
                primary: Color(red: 0.60, green: 0.40, blue: 0.20),
                secondary: Color(red: 0.24, green: 0.30, blue: 0.48),
                highlight: Color(red: 0.74, green: 0.54, blue: 0.30)
            )
        }
        if lower.contains("amber") || lower.contains("drift") {
            return B2AuraPalette(
                primary: Color(red: 0.68, green: 0.42, blue: 0.32),
                secondary: Color(red: 0.26, green: 0.32, blue: 0.58),
                highlight: Color(red: 0.80, green: 0.56, blue: 0.40)
            )
        }
        let hash = seed.utf8.reduce(5381) { (($0 &<< 5) &+ $0) &+ Int($1) }
        let h1 = Double(abs(hash) % 360) / 360.0
        let h2 = (h1 + 0.16).truncatingRemainder(dividingBy: 1.0)
        return B2AuraPalette(
            primary: Color(hue: h1, saturation: 0.54, brightness: 0.56),
            secondary: Color(hue: h2, saturation: 0.50, brightness: 0.48),
            highlight: Color(hue: h1, saturation: 0.42, brightness: 0.68)
        )
    }
}

/// Signature "Sound-to-Light" atmospheric glass stage:
/// Turning AEQ On blooms rich album-derived colour across upper and lower stage so
/// floating glass controls refract real colour; turning AEQ Off cools and dims the stage.
struct B2AmbientBackdrop: View {
    var cover: CGImage? = nil
    var seed: String = "Midnight Horizon"
    var intensity: Double = 1.0
    var enhanced: Bool = true
    var eqEnergy: Double = 0.0
    var cornerRadius: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = B2AuraPalette.from(cover: cover, seed: seed)
        let eqLift = enhanced ? min(0.18, max(0, eqEnergy) * 0.02) : 0
        let energy = (intensity + eqLift) * (enhanced ? 1.0 : 0.36)
        let stage = ZStack {
            LinearGradient(
                colors: enhanced
                    ? [
                        Color(red: 0.088, green: 0.094, blue: 0.148),
                        Color(red: 0.072, green: 0.074, blue: 0.118),
                        Color(red: 0.062, green: 0.060, blue: 0.094),
                    ]
                    : [
                        Color(red: 0.076, green: 0.080, blue: 0.102),
                        Color(red: 0.064, green: 0.068, blue: 0.086),
                        Color(red: 0.052, green: 0.056, blue: 0.070),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if !reduceTransparency {
                // Upper-left primary colour wash behind top chrome & cover art
                RadialGradient(
                    colors: [palette.primary.opacity(0.74 * energy), palette.primary.opacity(0.22 * energy), .clear],
                    center: UnitPoint(x: 0.18, y: 0.22),
                    startRadius: 16,
                    endRadius: 420
                )
                // Mid-right secondary warm wash hugging artwork & EQ curve
                RadialGradient(
                    colors: [palette.secondary.opacity(0.68 * energy), palette.secondary.opacity(0.20 * energy), .clear],
                    center: UnitPoint(x: 0.86, y: 0.42),
                    startRadius: 14,
                    endRadius: 390
                )
                // Lower-third ambient colour pool so transport, utility pills & mini-player refract colour
                RadialGradient(
                    colors: [
                        (enhanced ? B2.champagneWarm : palette.highlight).opacity(0.42 * energy),
                        palette.primary.opacity(0.24 * energy),
                        .clear,
                    ],
                    center: UnitPoint(x: 0.50, y: 0.86),
                    startRadius: 24,
                    endRadius: 420
                )
                // Restrained dark veil (0.14) preserving WCAG AA+ contrast without flattening colour
                Color(red: 0.045, green: 0.048, blue: 0.072).opacity(enhanced ? 0.14 : 0.24)
            }
        }
        Group {
            if cornerRadius > 0 {
                stage
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                stage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: enhanced)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: eqEnergy)
        .ignoresSafeArea(.all)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Smooth Apple Music-style bottom ambient gradient scrim that sits above scrolled lists
/// and below the floating Mini-Player & 4-tab bar, extending seamlessly to the bottom edge.
struct B2BottomDockScrim: View {
    var height: CGFloat = 204
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color(red: 0.055, green: 0.058, blue: 0.088).opacity(reduceTransparency ? 0.84 : 0.44), location: 0.32),
                    .init(color: Color(red: 0.048, green: 0.050, blue: 0.076).opacity(reduceTransparency ? 0.94 : 0.78), location: 0.66),
                    .init(color: Color(red: 0.044, green: 0.046, blue: 0.070).opacity(reduceTransparency ? 0.98 : 0.90), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Unified Liquid Glass Surface Modifiers (Native iOS 26+ Glass + Quiet Content Cards + Accessibility)

private struct B2ContentCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tintOpacity: Double
    let brightRim: Bool
    let warmRim: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let highContrast = contrast == .increased
        content
            .background {
                if reduceTransparency {
                    shape.fill(B2.solidSurface)
                } else {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.08),
                                    Color(red: 0.095, green: 0.10, blue: 0.14).opacity(tintOpacity),
                                    Color(red: 0.07, green: 0.075, blue: 0.11).opacity(tintOpacity + 0.10),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    B2.specularRim(bright: brightRim, warm: warmRim, highContrast: highContrast),
                    lineWidth: highContrast ? 1.5 : 1
                )
            )
    }
}

private struct B2GlassCapsuleModifier: ViewModifier {
    let active: Bool
    let tintOpacity: Double
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let highContrast = contrast == .increased
        if reduceTransparency {
            content
                .background(active ? B2.champagne.opacity(0.24) : B2.solidSurface, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        B2.specularRim(bright: active, warm: active, highContrast: highContrast),
                        lineWidth: highContrast ? 1.5 : 1
                    )
                )
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content
                    .glassEffect(
                        active
                            ? (interactive ? .regular.tint(B2.champagne.opacity(0.26)).interactive() : .regular.tint(B2.champagne.opacity(0.26)))
                            : (interactive ? .regular.interactive() : .regular),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            B2.specularRim(bright: active, warm: active, highContrast: highContrast),
                            lineWidth: highContrast ? 1.4 : 0.7
                        ).allowsHitTesting(false)
                    )
            } else {
                fallbackCapsule(content, highContrast: highContrast)
            }
            #else
            fallbackCapsule(content, highContrast: highContrast)
            #endif
        }
    }

    private func fallbackCapsule(_ content: Content, highContrast: Bool) -> some View {
        content
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(
                        LinearGradient(
                            colors: active
                                ? [B2.champagne.opacity(0.24), B2.champagneDeep.opacity(0.10)]
                                : [Color.white.opacity(0.09), Color(red: 0.10, green: 0.105, blue: 0.145).opacity(tintOpacity)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .overlay(
                Capsule().strokeBorder(
                    B2.specularRim(bright: active, warm: active, highContrast: highContrast),
                    lineWidth: highContrast ? 1.5 : 1
                )
            )
    }
}

private struct B2GlassCircleModifier: ViewModifier {
    let size: CGFloat
    let active: Bool
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let highContrast = contrast == .increased
        let sized = content.frame(width: size, height: size)
        if reduceTransparency {
            sized
                .background(active ? B2.champagne.opacity(0.24) : B2.solidSurface, in: Circle())
                .overlay(
                    Circle().strokeBorder(
                        B2.specularRim(bright: active, warm: active, highContrast: highContrast),
                        lineWidth: highContrast ? 1.5 : 1
                    )
                )
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                sized
                    .glassEffect(
                        active
                            ? (interactive ? .regular.tint(B2.champagne.opacity(0.24)).interactive() : .regular.tint(B2.champagne.opacity(0.24)))
                            : (interactive ? .regular.interactive() : .regular),
                        in: Circle()
                    )
                    .overlay(
                        Circle().strokeBorder(
                            B2.specularRim(bright: active, warm: active, highContrast: highContrast),
                            lineWidth: highContrast ? 1.4 : 0.7
                        ).allowsHitTesting(false)
                    )
            } else {
                fallbackCircle(sized, highContrast: highContrast)
            }
            #else
            fallbackCircle(sized, highContrast: highContrast)
            #endif
        }
    }

    private func fallbackCircle<V: View>(_ content: V, highContrast: Bool) -> some View {
        content
            .background {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().fill(
                        LinearGradient(
                            colors: active
                                ? [B2.champagne.opacity(0.24), B2.champagneDeep.opacity(0.12)]
                                : [Color.white.opacity(0.10), Color(red: 0.11, green: 0.115, blue: 0.16).opacity(0.46)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .overlay(
                Circle().strokeBorder(
                    B2.specularRim(bright: active, warm: active, highContrast: highContrast),
                    lineWidth: highContrast ? 1.5 : 1
                )
            )
    }
}

private struct B2FloatingDockModifier: ViewModifier {
    let cornerRadius: CGFloat
    let warm: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let highContrast = contrast == .increased
        if reduceTransparency {
            content
                .background(B2.solidSurface, in: shape)
                .overlay(shape.strokeBorder(B2.specularRim(bright: true, warm: warm, highContrast: highContrast), lineWidth: highContrast ? 1.5 : 1))
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content
                    .background(
                        shape.fill(Color(red: 0.068, green: 0.072, blue: 0.106).opacity(highContrast ? 0.64 : 0.46))
                    )
                    .glassEffect(
                        .regular.tint(Color(red: 0.085, green: 0.090, blue: 0.132).opacity(highContrast ? 0.44 : 0.28)).interactive(),
                        in: shape
                    )
                    .overlay(
                        shape.strokeBorder(
                            B2.specularRim(bright: true, warm: warm, highContrast: highContrast),
                            lineWidth: highContrast ? 1.4 : 0.9
                        ).allowsHitTesting(false)
                    )
            } else {
                content.modifier(B2ContentCardModifier(cornerRadius: cornerRadius, tintOpacity: 0.58, brightRim: true, warmRim: warm))
            }
            #else
            content.modifier(B2ContentCardModifier(cornerRadius: cornerRadius, tintOpacity: 0.58, brightRim: true, warmRim: warm))
            #endif
        }
    }
}

extension View {
    func b2GlassCard(cornerRadius: CGFloat = 24, tintOpacity: Double = 0.36, brightRim: Bool = false, warmRim: Bool = false) -> some View {
        modifier(B2ContentCardModifier(cornerRadius: cornerRadius, tintOpacity: tintOpacity, brightRim: brightRim, warmRim: warmRim))
    }

    func b2FloatingDock(cornerRadius: CGFloat = 26, warm: Bool = false) -> some View {
        modifier(B2FloatingDockModifier(cornerRadius: cornerRadius, warm: warm))
    }

    func b2GlassCapsule(active: Bool = false, tintOpacity: Double = 0.36, interactive: Bool = true) -> some View {
        modifier(B2GlassCapsuleModifier(active: active, tintOpacity: tintOpacity, interactive: interactive))
    }

    func b2GlassCircle(size: CGFloat = 46, active: Bool = false, interactive: Bool = true) -> some View {
        modifier(B2GlassCircleModifier(size: size, active: active, interactive: interactive))
    }
}

/// Wraps grouped floating controls in native GlassEffectContainer on iOS 26+.
struct B2GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

// MARK: - Unmistakable Warm-Champagne Glowing `On` Switch (Replaces Original/Processed)

struct B2OnSwitch: View {
    let isOn: Bool
    var disabled: Bool = false
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let highContrast = contrast == .increased
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { toggle() }
        } label: {
            HStack(spacing: 5) {
                if isOn {
                    Text("On")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(B2.ink)
                        .padding(.leading, 9)
                        .lineLimit(1)
                    thumb
                        .padding(.trailing, 3)
                } else {
                    thumb
                        .padding(.leading, 3)
                    Text("Off")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.trailing, 8)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 62, minHeight: 32)
            .background {
                Capsule()
                    .fill(
                        isOn
                            ? LinearGradient(
                                colors: [Color(red: 0.74, green: 0.61, blue: 0.44), B2.champagneDeep, B2.champagne],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            : LinearGradient(
                                colors: reduceTransparency
                                    ? [B2.solidSurface, B2.solidSurface]
                                    : [Color.white.opacity(0.11), Color(red: 0.11, green: 0.115, blue: 0.16).opacity(0.62)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            isOn
                                ? LinearGradient(colors: [B2.ivory.opacity(highContrast ? 0.95 : 0.76), B2.champagne.opacity(0.38)], startPoint: .top, endPoint: .bottom)
                                : B2.specularRim(highContrast: highContrast),
                            lineWidth: highContrast ? 1.5 : 1
                        )
                    }
                    .shadow(color: isOn ? B2.champagne.opacity(0.50) : .clear, radius: 12, y: 2)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .accessibilityLabel("AEQ Enhancement")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint(isOn ? "Turn off to hear bypassed audio" : "Turn on to hear enhanced audio")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var thumb: some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: isOn ? [.white, Color(red: 1.0, green: 0.99, blue: 0.96)] : [Color.white.opacity(0.86), Color.white.opacity(0.66)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: 26, height: 26)
            .shadow(color: isOn ? Color.white.opacity(0.75) : .black.opacity(0.35), radius: isOn ? 6 : 2, y: 1)
    }
}

// MARK: - Champagne Audio-Synced Playing Bars

struct B2PlayingBars: View {
    @ObservedObject var meter: AudioLevelMeter
    var active: Bool = true
    var height: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func barLevels(bands: [Float], active: Bool) -> [CGFloat] {
        guard active, bands.count == 4 else { return [0, 0, 0] }
        let bass = CGFloat(max(0, min(1, bands[0])))
        let mid = CGFloat(max(0, min(1, max(bands[1], bands[2] * 0.88))))
        let treble = CGFloat(max(0, min(1, max(bands[3], bands[2] * 0.62))))
        return [bass, mid, treble]
    }

    private var levels: [CGFloat] {
        Self.barLevels(bands: meter.bands, active: active)
    }

    var body: some View {
        let current = levels
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [B2.ivory, B2.champagne, B2.champagneWarm],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 3, height: max(3, 3 + (height - 3) * current[index]))
            }
        }
        .frame(height: height, alignment: .bottom)
        .shadow(color: active ? B2.champagne.opacity(0.45) : .clear, radius: 4)
        .animation(reduceMotion ? nil : .linear(duration: 0.045), value: current)
        .accessibilityHidden(true)
    }
}

// MARK: - Studio Procedural Artwork (100% Synthetic & Copyright-Free)

struct B2ProceduralArt: View {
    let seed: String
    let side: CGFloat
    var cornerRadius: CGFloat? = nil
    var showBorder: Bool = true

    var body: some View {
        let lower = seed.lowercased()
        let radius = cornerRadius ?? min(24, side * 0.16)
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let w = size.width
            let h = size.height
            if lower.contains("midnight") || lower.contains("horizon") {
                drawMidnightHorizon(&context, rect: rect, w: w, h: h)
            } else if lower.contains("analog") || lower.contains("tape") {
                drawAnalogTape(&context, rect: rect, w: w, h: h)
            } else if lower.contains("glass") || lower.contains("harmonic") || lower.contains("refraction") {
                drawGlassHarmonics(&context, rect: rect, w: w, h: h)
            } else if lower.contains("velvet") || lower.contains("nocturne") || lower.contains("after hours") {
                drawVelvetNocturne(&context, rect: rect, w: w, h: h)
            } else if lower.contains("studio") || lower.contains("master") || lower.contains("session") {
                drawStudioMasters(&context, rect: rect, w: w, h: h)
            } else if lower.contains("amber") || lower.contains("drift") {
                drawAmberDrift(&context, rect: rect, w: w, h: h)
            } else {
                drawAtmosphericFallback(&context, rect: rect, w: w, h: h, seed: seed)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            if showBorder {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(B2.specularRim(bright: side >= 140), lineWidth: side >= 140 ? 1 : 0.75)
            }
        }
        .accessibilityHidden(true)
    }

    private func drawMidnightHorizon(_ context: inout GraphicsContext, rect: CGRect, w: CGFloat, h: CGFloat) {
        context.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.04, green: 0.07, blue: 0.16),
                Color(red: 0.08, green: 0.14, blue: 0.30),
                Color(red: 0.14, green: 0.13, blue: 0.22),
            ]),
            startPoint: .zero, endPoint: CGPoint(x: w, y: h)
        ))
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: w * 0.14))
            var upperWave = Path()
            upperWave.move(to: CGPoint(x: -w * 0.1, y: h * 0.42))
            upperWave.addCurve(
                to: CGPoint(x: w * 1.1, y: h * 0.56),
                control1: CGPoint(x: w * 0.28, y: h * 0.08),
                control2: CGPoint(x: w * 0.64, y: h * 0.78)
            )
            upperWave.addLine(to: CGPoint(x: w * 1.1, y: h * 0.88))
            upperWave.addLine(to: CGPoint(x: -w * 0.1, y: h * 0.88))
            upperWave.closeSubpath()
            layer.fill(upperWave, with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.44, green: 0.64, blue: 0.94).opacity(0.84),
                    Color(red: 0.88, green: 0.84, blue: 0.78).opacity(0.76),
                    Color(red: 0.88, green: 0.58, blue: 0.32).opacity(0.90),
                ]),
                startPoint: CGPoint(x: w * 0.08, y: h * 0.22),
                endPoint: CGPoint(x: w * 0.92, y: h * 0.82)
            ))
        }
        context.fill(Path(rect), with: .radialGradient(
            Gradient(colors: [
                Color(red: 0.96, green: 0.70, blue: 0.42).opacity(0.82),
                Color(red: 0.70, green: 0.44, blue: 0.26).opacity(0.30),
                .clear,
            ]),
            center: CGPoint(x: w * 0.82, y: h * 0.84),
            startRadius: 0, endRadius: w * 0.65
        ))
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: w * 0.028))
            var ribbon = Path()
            ribbon.move(to: CGPoint(x: -w * 0.08, y: h * 0.30))
            ribbon.addCurve(
                to: CGPoint(x: w * 1.08, y: h * 0.62),
                control1: CGPoint(x: w * 0.26, y: h * 0.28),
                control2: CGPoint(x: w * 0.55, y: h * 0.76)
            )
            layer.stroke(ribbon, with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.62, green: 0.78, blue: 1.0),
                    Color.white.opacity(0.95),
                    Color(red: 0.97, green: 0.84, blue: 0.64),
                ]),
                startPoint: CGPoint(x: 0, y: h * 0.3),
                endPoint: CGPoint(x: w, y: h * 0.65)
            ), lineWidth: max(2, w * 0.045))
        }
        context.fill(Path(rect), with: .radialGradient(
            Gradient(colors: [Color(red: 0.03, green: 0.05, blue: 0.14).opacity(0.88), .clear]),
            center: CGPoint(x: w * 0.12, y: h * 0.92),
            startRadius: 0, endRadius: w * 0.62
        ))
    }

    private func drawAnalogTape(_ context: inout GraphicsContext, rect: CGRect, w: CGFloat, h: CGFloat) {
        context.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.22, green: 0.17, blue: 0.13),
                Color(red: 0.12, green: 0.10, blue: 0.09),
                Color(red: 0.07, green: 0.06, blue: 0.07),
            ]),
            startPoint: .zero, endPoint: CGPoint(x: w, y: h)
        ))
        let center = CGPoint(x: w * 0.5, y: h * 0.52)
        context.fill(Path(rect), with: .radialGradient(
            Gradient(colors: [Color(red: 0.90, green: 0.74, blue: 0.52).opacity(0.32), .clear]),
            center: CGPoint(x: w * 0.42, y: h * 0.34),
            startRadius: 0, endRadius: w * 0.68
        ))
        let outerR = w * 0.36
        let reel = CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)
        context.fill(Path(ellipseIn: reel), with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.88, green: 0.79, blue: 0.64),
                Color(red: 0.56, green: 0.46, blue: 0.34),
                Color(red: 0.32, green: 0.25, blue: 0.18),
            ]),
            startPoint: CGPoint(x: reel.minX, y: reel.minY),
            endPoint: CGPoint(x: reel.maxX, y: reel.maxY)
        ))
        for step in 1...6 {
            let r = outerR * (0.36 + Double(step) * 0.095)
            let ring = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            context.stroke(Path(ellipseIn: ring), with: .color(.black.opacity(0.24)), lineWidth: max(0.6, w * 0.008))
        }
        for i in 0..<3 {
            let angle = Double(i) * (2 * .pi / 3) - .pi / 2
            let cx = center.x + cos(angle) * outerR * 0.56
            let cy = center.y + sin(angle) * outerR * 0.56
            let r = outerR * 0.22
            context.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)),
                         with: .color(Color(red: 0.11, green: 0.09, blue: 0.08)))
        }
        let hubR = outerR * 0.24
        context.fill(Path(ellipseIn: CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2)),
                     with: .color(Color(red: 0.16, green: 0.13, blue: 0.11)))
        let pinR = outerR * 0.09
        context.fill(Path(ellipseIn: CGRect(x: center.x - pinR, y: center.y - pinR, width: pinR * 2, height: pinR * 2)),
                     with: .color(B2.champagne))
    }

    private func drawGlassHarmonics(_ context: inout GraphicsContext, rect: CGRect, w: CGFloat, h: CGFloat) {
        context.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.12, green: 0.15, blue: 0.28),
                Color(red: 0.24, green: 0.20, blue: 0.38),
                Color(red: 0.10, green: 0.14, blue: 0.26),
            ]),
            startPoint: .zero, endPoint: CGPoint(x: w, y: h)
        ))
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: w * 0.11))
            let orbs: [(CGPoint, CGFloat, Color)] = [
                (CGPoint(x: w * 0.32, y: h * 0.34), w * 0.36, Color(red: 0.62, green: 0.78, blue: 0.98).opacity(0.76)),
                (CGPoint(x: w * 0.70, y: h * 0.42), w * 0.32, Color(red: 0.84, green: 0.58, blue: 0.82).opacity(0.68)),
                (CGPoint(x: w * 0.46, y: h * 0.72), w * 0.34, Color(red: 0.94, green: 0.82, blue: 0.68).opacity(0.54)),
            ]
            for (c, r, col) in orbs {
                layer.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(col))
            }
        }
        for (cx, cy, r) in [(0.38, 0.40, 0.25), (0.60, 0.56, 0.21)] {
            let circle = CGRect(x: w * (cx - r), y: h * (cy - r), width: w * r * 2, height: h * r * 2)
            context.fill(Path(ellipseIn: circle), with: .linearGradient(
                Gradient(colors: [.white.opacity(0.14), .white.opacity(0.02)]),
                startPoint: CGPoint(x: circle.minX, y: circle.minY),
                endPoint: CGPoint(x: circle.maxX, y: circle.maxY)
            ))
            context.stroke(Path(ellipseIn: circle), with: .linearGradient(
                Gradient(colors: [.white.opacity(0.38), .white.opacity(0.04)]),
                startPoint: CGPoint(x: circle.minX, y: circle.minY),
                endPoint: CGPoint(x: circle.maxX, y: circle.maxY)
            ), lineWidth: max(0.8, w * 0.008))
        }
    }

    private func drawVelvetNocturne(_ context: inout GraphicsContext, rect: CGRect, w: CGFloat, h: CGFloat) {
        context.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.09, green: 0.05, blue: 0.16),
                Color(red: 0.18, green: 0.08, blue: 0.26),
                Color(red: 0.06, green: 0.04, blue: 0.12),
            ]),
            startPoint: .zero, endPoint: CGPoint(x: w, y: h)
        ))
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: w * 0.10))
            var silk = Path()
            silk.move(to: CGPoint(x: -w * 0.1, y: h * 0.72))
            silk.addCurve(
                to: CGPoint(x: w * 1.1, y: h * 0.28),
                control1: CGPoint(x: w * 0.25, y: h * 0.92),
                control2: CGPoint(x: w * 0.70, y: h * 0.06)
            )
            layer.stroke(silk, with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.78, green: 0.26, blue: 0.58),
                    Color(red: 0.96, green: 0.62, blue: 0.68),
                    Color(red: 0.52, green: 0.36, blue: 0.92),
                ]),
                startPoint: CGPoint(x: 0, y: h * 0.75),
                endPoint: CGPoint(x: w, y: h * 0.25)
            ), lineWidth: w * 0.22)
        }
        var crest = Path()
        crest.move(to: CGPoint(x: -w * 0.05, y: h * 0.70))
        crest.addCurve(
            to: CGPoint(x: w * 1.05, y: h * 0.30),
            control1: CGPoint(x: w * 0.28, y: h * 0.85),
            control2: CGPoint(x: w * 0.68, y: h * 0.14)
        )
        context.stroke(crest, with: .linearGradient(
            Gradient(colors: [Color(red: 0.98, green: 0.74, blue: 0.78).opacity(0.85), Color(red: 0.74, green: 0.64, blue: 1.0).opacity(0.7)]),
            startPoint: .zero, endPoint: CGPoint(x: w, y: h)
        ), lineWidth: max(1.5, w * 0.018))
    }

    private func drawStudioMasters(_ context: inout GraphicsContext, rect: CGRect, w: CGFloat, h: CGFloat) {
        context.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.10, green: 0.09, blue: 0.11),
                Color(red: 0.17, green: 0.12, blue: 0.09),
                Color(red: 0.06, green: 0.06, blue: 0.08),
            ]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: h)
        ))
        context.fill(Path(rect), with: .radialGradient(
            Gradient(colors: [
                Color(red: 0.96, green: 0.68, blue: 0.34).opacity(0.72),
                Color(red: 0.62, green: 0.34, blue: 0.16).opacity(0.28),
                .clear,
            ]),
            center: CGPoint(x: w * 0.56, y: h * 0.42),
            startRadius: 0, endRadius: w * 0.64
        ))
        let slats = 11
        for i in 0..<slats {
            let x = w * (Double(i) / Double(slats))
            let bar = CGRect(x: x, y: 0, width: w / Double(slats) * 0.52, height: h)
            context.fill(Path(bar), with: .linearGradient(
                Gradient(colors: [.white.opacity(0.11), .clear, .black.opacity(0.32)]),
                startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: x + bar.width, y: 0)
            ))
        }
    }

    private func drawAmberDrift(_ context: inout GraphicsContext, rect: CGRect, w: CGFloat, h: CGFloat) {
        context.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.14, green: 0.18, blue: 0.34),
                Color(red: 0.44, green: 0.32, blue: 0.42),
                Color(red: 0.86, green: 0.60, blue: 0.40),
                Color(red: 0.28, green: 0.21, blue: 0.29),
                Color(red: 0.09, green: 0.11, blue: 0.20),
            ]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: h)
        ))
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: w * 0.10))
            layer.fill(Path(ellipseIn: CGRect(x: w * 0.18, y: h * 0.34, width: w * 0.68, height: h * 0.34)),
                       with: .color(Color(red: 1.0, green: 0.82, blue: 0.58).opacity(0.70)))
            layer.fill(Path(ellipseIn: CGRect(x: w * 0.26, y: h * 0.64, width: w * 0.52, height: h * 0.24)),
                       with: .color(Color(red: 0.90, green: 0.64, blue: 0.44).opacity(0.32)))
        }
        let band = CGRect(x: 0, y: h * 0.61, width: w, height: h * 0.06)
        context.fill(Path(band), with: .linearGradient(
            Gradient(colors: [.clear, B2.ivory.opacity(0.26), .clear]),
            startPoint: CGPoint(x: 0, y: band.minY), endPoint: CGPoint(x: 0, y: band.maxY)
        ))
    }

    private func drawAtmosphericFallback(_ context: inout GraphicsContext, rect: CGRect, w: CGFloat, h: CGFloat, seed: String) {
        let palette = B2AuraPalette.seeded(seed)
        context.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [B2.obsidian, palette.primary, palette.secondary]),
            startPoint: .zero, endPoint: CGPoint(x: w, y: h)
        ))
        context.fill(Path(rect), with: .radialGradient(
            Gradient(colors: [palette.highlight.opacity(0.72), .clear]),
            center: CGPoint(x: w * 0.66, y: h * 0.38),
            startRadius: 0, endRadius: w * 0.62
        ))
    }

    @MainActor
    static func makeCGImage(seed: String, side: CGFloat = 512) -> CGImage? {
        let renderer = ImageRenderer(content: B2ProceduralArt(seed: seed, side: side))
        renderer.scale = 1
        renderer.isOpaque = true
        return renderer.cgImage
    }
}

#if DEBUG && targetEnvironment(simulator)
// MARK: - Synthetic B2 Demo Catalog (100% Original Synthetic Tracks, Simulator QA Only)

enum B2DemoCatalog {
    struct Entry {
        let title: String
        let artist: String
        let album: String
        let ext: String
        let duration: Double
    }

    static let entries: [Entry] = [
        Entry(title: "Midnight Horizon", artist: "AEQ Studio", album: "Midnight Horizon", ext: "flac", duration: 222),
        Entry(title: "Analog Tape", artist: "Julian Vance", album: "Tape Studies", ext: "flac", duration: 258),
        Entry(title: "Glass Harmonics", artist: "Elena Rostova", album: "Refractions", ext: "alac", duration: 235),
        Entry(title: "Velvet Nocturne", artist: "Klara & Co.", album: "After Hours", ext: "flac", duration: 304),
        Entry(title: "Studio Masters", artist: "Miles Thornton", album: "Session Four", ext: "wav", duration: 281),
        Entry(title: "Amber Drift", artist: "Sora Takahashi", album: "Horizon Line", ext: "flac", duration: 209),
    ]

    static func duration(forTitle title: String) -> Double? {
        entries.first { $0.title == title }?.duration
    }
}
#endif

// MARK: - Glowing Warm-Champagne Scrubber

/// One seek gesture and one accessibility representation for both player sizes.
/// Timestamps align flush to the exact scrubber track inset (8 pt).
struct TrackPosition: View {
    let duration: Double
    let position: Double
    let seek: (Double) -> Void
    var short = false
    var fullWidth = false
    var enhanced = true
    var trackID: String? = nil
    @State private var scrubPosition: Double?
    @State private var optimisticTarget: Double?
    @State private var optimisticDeadline: Date?

    private var activeOptimisticTarget: Double? {
        guard let target = optimisticTarget,
              let deadline = optimisticDeadline,
              Date() < deadline else { return nil }
        return target
    }

    private func commitSeek(_ target: Double) {
        let clamped = min(duration, max(0, target))
        optimisticTarget = clamped
        optimisticDeadline = Date().addingTimeInterval(2.5)
        seek(clamped)
    }

    private func skip(_ forward: Bool) -> some View {
        Button { commitSeek((activeOptimisticTarget ?? position) + (forward ? 15 : -15)) } label: {
            Image(systemName: forward ? "goforward.15" : "gobackward.15")
                .font(.body.weight(.medium)).foregroundStyle(.white.opacity(0.85))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel(forward ? "Forward 15 seconds" : "Back 15 seconds")
        .disabled(forward ? position >= duration : position <= 0)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            if !fullWidth { skip(false).padding(.top, short ? -8 : -6) }
            timeline
            if !fullWidth { skip(true).padding(.top, short ? -8 : -6) }
        }
        .disabled(duration <= 0)
        .onChange(of: trackID) { _, _ in
            scrubPosition = nil
            optimisticTarget = nil
            optimisticDeadline = nil
        }
        .onChange(of: position) { _, nextPosition in
            guard let target = optimisticTarget else { return }
            if abs(nextPosition - target) <= 1.2 || (optimisticDeadline.map { Date() >= $0 } ?? true) {
                optimisticTarget = nil
                optimisticDeadline = nil
            }
        }
    }

    private var timeline: some View {
        let seconds = scrubPosition ?? activeOptimisticTarget ?? position
        let scrubbing = scrubPosition != nil
        let inset: CGFloat = 8
        return VStack(spacing: 4) {
            GeometryReader { geo in
                let thumbDiameter: CGFloat = scrubbing ? 16 : 11
                let width = max(1, geo.size.width - inset * 2)
                let fraction = min(1, max(0, seconds / max(0.001, duration)))
                let offset = width * fraction
                let timeAt = { (x: CGFloat) in duration * min(1, max(0, (x - inset) / width)) }
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.18))
                        .frame(height: 4.5)
                        .padding(.horizontal, inset)
                    Capsule()
                        .fill(
                            enhanced
                                ? LinearGradient(
                                    colors: [B2.champagneWarm, B2.champagneDeep, B2.ivory],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                : LinearGradient(
                                    colors: [.white.opacity(0.55), .white.opacity(0.82)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                        )
                        .frame(width: max(4, offset), height: 4.5)
                        .padding(.leading, inset)
                        .shadow(color: enhanced ? B2.champagne.opacity(0.68) : .clear, radius: 6, y: 0)
                    Circle()
                        .fill(enhanced ? B2.ivory : .white)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .shadow(color: enhanced ? B2.champagne.opacity(0.90) : .black.opacity(0.4), radius: scrubbing ? 8 : 5)
                        .offset(x: inset + offset - thumbDiameter / 2)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .overlay {
                    HorizontalAdjustment(
                        preview: { scrubPosition = $0.map(timeAt) },
                        commit: { commitSeek(timeAt($0)) },
                        tapToSeek: true
                    )
                }
            }
            .frame(height: 44)
            .padding(.vertical, short ? -6 : -4)
            .accessibilityRepresentation {
                let end = max(0.001, duration)
                Slider(value: Binding(get: { seconds }, set: { commitSeek($0) }),
                       in: 0...end, step: min(1, end)) {
                    Text("Track position")
                }.accessibilityCustomContent("Elapsed", Text(B2.clock(seconds)), importance: .high)
            }
            HStack {
                Text(B2.clock(seconds))
                Spacer()
                Text(duration > 0 ? B2.clock(duration) : "–:––")
            }
            .padding(.horizontal, inset)
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(B2.subdued)
        }
        .disabled(duration <= 0)
    }
}

/// iOS owns route discovery, available destinations and the selection UI.
/// The local DSP stays in front of the system audio route, including AirPlay.
struct OutputPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = UIColor(B2.champagne)
        picker.activeTintColor = UIColor(B2.ivory)
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}

#if DEBUG && targetEnvironment(simulator)
extension OwnedPlayer {
    static func previewLibrary() -> OwnedPlayer {
        let args = CommandLine.arguments
        if args.contains("--qa-b2") {
            return b2DemoLibrary()
        }
        let sample = fixture(editor: !args.contains("catalog"))
        if args.contains("empty") { sample.songs = []; sample.selection = nil }
        if args.contains("playing") { sample.playback.isPlaying = true }
        if args.contains(where: { $0.hasPrefix("--parity-") }) {
            for i in sample.songs.indices { sample.songs[i].lufs = -14 }
            sample.songs.swapAt(0, 2)
            sample.selection = sample.songs[2]
            sample.values.boost = 0.15
            if let record = sample.record {
                sample.record = LibraryRecord(id: record.id, analysis: record.analysis,
                    presets: ["clarity": .init(values: sample.values, baseline: LibraryValues(), revision: 2)])
            }
        }
        return sample
    }

    static func b2DemoLibrary() -> OwnedPlayer {
        let args = CommandLine.arguments
        let player = OwnedPlayer(defaults: nil)
        player.connected = true
        if args.contains("empty") {
            player.songs = []
            player.selection = nil
            return player
        }
        let demoSongs: [OwnedSong] = B2DemoCatalog.entries.enumerated().map { idx, entry in
            let hex = String(format: "%064x", idx + 0xB201)
            let title = (idx == 0 && args.contains("long-title"))
                ? "Midnight Horizon (Extended Studio Master — Live at Reykjavik Hall)"
                : entry.title
            return OwnedSong(id: hex, title: title, artist: entry.artist, album: entry.album,
                             ext: entry.ext, lufs: -13.6 + Double(idx) * 0.4, lra: 7.4)
        }
        player.songs = demoSongs
        let first = demoSongs[0]
        let artSeed = args.contains("bright-art") ? "Amber Drift" : first.title
        player.cover = B2ProceduralArt.makeCGImage(seed: artSeed, side: 480)
        player.selection = first
        let values = LibraryValues(bass: 2.75, presence: -1.25, air: 2.0, width: 1.12, crossfeed: 0.10, space: 0.24, boost: 0.15, gain: -2.0)
        let baseline = LibraryValues()
        let presets = Dictionary(uniqueKeysWithValues: Reference.allCases.map { ref in
            (ref.rawValue, LibraryRecord.Setting(values: ref == .sony ? values : baseline, baseline: baseline, revision: 3))
        })
        player.record = LibraryRecord(
            id: first.id,
            analysis: .init(lufs: -13.6, truePeak: -0.8, lra: 7.4),
            presets: presets
        )
        player.profile = .sony
        player.values = values
        if args.contains("eq") {
            player.values.air = 2.25
        }
        player.playback = PhonePlayback(
            title: first.title,
            duration: B2DemoCatalog.entries[0].duration,
            position: 84,
            rate: 48000,
            channels: 2,
            isPlaying: !args.contains("stream"),
            isLoading: false,
            message: ""
        )
        player.meter.update(bands: [0.76, 0.88, 0.68, 0.58], rms: 0.72, peak: 0.42)
        player.applyResolvedEQ(syncScope: true)
        if args.contains("stream") && !args.contains("with-library") {
            player.selection = nil
        }
        return player
    }
}
#endif
