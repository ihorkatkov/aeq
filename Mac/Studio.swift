import AppKit
import SwiftUI

// MARK: - Warm Champagne & Dark Liquid Glass Palette

let champagne = Color(red: 0.953, green: 0.875, blue: 0.757)       // #F3DFC1
let champagneDeep = Color(red: 0.914, green: 0.812, blue: 0.651)   // #E9CFA6
let ivory = Color(red: 0.965, green: 0.945, blue: 0.918)           // #F6F1EA
let ice = champagne
let silver = Color(red: 0.77, green: 0.77, blue: 0.82)
let ink = Color(red: 0.08, green: 0.08, blue: 0.10)

enum GlassRenderMode {
    case liveWindow
    case offscreenGlass
}

struct AlbumAura {
    let upperLeft: Color
    let lowerRight: Color

    static let neutral = AlbumAura(
        upperLeft: Color(red: 0.36, green: 0.48, blue: 0.76),
        lowerRight: champagneDeep
    )
}

// MARK: - Real macOS Translucent Backdrop & Window Chrome

final class DraggableVisualEffectView: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

final class WindowDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowDragNSView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct LiquidGlassBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = DraggableVisualEffectView()
        configure(view)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        configure(view)
    }

    private func configure(_ view: NSVisualEffectView) {
        view.material = material
        view.blendingMode = blending
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        if cornerRadius > 0 {
            view.layer?.cornerRadius = cornerRadius
            view.layer?.cornerCurve = .continuous
            view.layer?.masksToBounds = true
        } else {
            view.layer?.cornerRadius = 0
            view.layer?.masksToBounds = false
        }
    }
}

private struct WindowChromeConfigurator: NSViewRepresentable {
    let compact: Bool
    let compactHeight: CGFloat
    let live: Bool
    let reduceMotion: Bool

    final class AttachObserverView: NSView {
        var onAttach: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onAttach?(window) }
        }
    }

    final class Coordinator {
        var compact: Bool?
        var compactHeight: CGFloat?
        var expandedSize: NSSize = NSSize(width: 940, height: 568)
        lazy var toolbar: NSToolbar = {
            let tb = NSToolbar(identifier: "aeq.studio.toolbar")
            tb.displayMode = .iconOnly
            tb.allowsUserCustomization = false
            tb.autosavesConfiguration = false
            return tb
        }()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AttachObserverView {
        let view = AttachObserverView()
        let state = context.coordinator
        view.onAttach = { [compact, compactHeight, live, reduceMotion] window in
            Self.apply(window: window, state: state, compact: compact, compactHeight: compactHeight, live: live, reduceMotion: reduceMotion)
        }
        return view
    }

    func updateNSView(_ view: AttachObserverView, context: Context) {
        let state = context.coordinator
        view.onAttach = { [compact, compactHeight, live, reduceMotion] window in
            Self.apply(window: window, state: state, compact: compact, compactHeight: compactHeight, live: live, reduceMotion: reduceMotion)
        }
        if let window = view.window {
            Self.apply(window: window, state: state, compact: compact, compactHeight: compactHeight, live: live, reduceMotion: reduceMotion)
        }
    }

    private static func apply(
        window: NSWindow,
        state: Coordinator,
        compact: Bool,
        compactHeight: CGFloat,
        live: Bool,
        reduceMotion: Bool
    ) {
        guard live else { return }

        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.hasShadow = true

        if !compact && window.frame.width >= 880 && window.frame.height >= 516 {
            state.expandedSize = window.frame.size
        }

        let modeChanged = state.compact != compact
        let heightChanged = compact && state.compactHeight != compactHeight
        guard modeChanged || heightChanged else { return }

        let wasInitial = state.compact == nil
        state.compact = compact
        state.compactHeight = compactHeight

        let targetSize = compact
            ? NSSize(width: Studio.compactWidth, height: compactHeight)
            : state.expandedSize
        let animate = !reduceMotion && !wasInitial && modeChanged

        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            let frame = window.frame
            if compact {
                window.toolbar = nil
                if !window.styleMask.contains(.fullScreen) {
                    window.styleMask = [.borderless]
                }
                window.isOpaque = false
                window.backgroundColor = .clear
                window.isMovableByWindowBackground = true
                window.hasShadow = true
            } else {
                if !window.styleMask.contains(.fullScreen) {
                    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                }
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.isOpaque = false
                window.backgroundColor = .clear
                window.isMovableByWindowBackground = true
                window.hasShadow = true
                if window.toolbar !== state.toolbar {
                    window.toolbar = state.toolbar
                }
                window.toolbarStyle = .unified
                for buttonType: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                    window.standardWindowButton(buttonType)?.isHidden = false
                }
            }

            let nextFrame: NSRect
            if wasInitial && !compact {
                nextFrame = frame
            } else {
                nextFrame = NSRect(
                    x: frame.minX,
                    y: frame.maxY - targetSize.height,
                    width: targetSize.width,
                    height: targetSize.height
                )
            }
            if window.frame != nextFrame {
                window.setFrame(nextFrame, display: true, animate: animate)
            }
            window.invalidateShadow()
        }
    }
}

// MARK: - Directional Two-Tone Album-Art Color Bleed

private enum AlbumPalette {
    private static var cache: [String: AlbumAura] = [:]

    static func aura(for image: NSImage?, key: String) -> AlbumAura {
        if let cached = cache[key] { return cached }
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .neutral
        }
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .neutral
        }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        // Buffer row 0 is the top of the drawn image in top-down CGContext pixel memory; rows side/2..<side are the lower half.
        func sampleRegion(xRange: Range<Int>, yRange: Range<Int>, fallback: Color) -> Color {
            var bestScore = -1.0
            var bestR = 0.0, bestG = 0.0, bestB = 0.0
            for y in yRange {
                for x in xRange {
                    let idx = (y * side + x) * 4
                    let r = Double(pixels[idx]) / 255.0
                    let g = Double(pixels[idx + 1]) / 255.0
                    let b = Double(pixels[idx + 2]) / 255.0
                    let maxC = max(r, max(g, b))
                    let minC = min(r, min(g, b))
                    let sat = maxC > 0.01 ? (maxC - minC) / maxC : 0
                    let luma = 0.299 * r + 0.587 * g + 0.114 * b
                    let score = sat * (1.0 - abs(luma - 0.52) * 1.2) + luma * 0.15
                    if score > bestScore && luma > 0.14 && luma < 0.92 {
                        bestScore = score
                        bestR = r
                        bestG = g
                        bestB = b
                    }
                }
            }
            guard bestScore >= 0 else { return fallback }
            let ns = NSColor(calibratedRed: bestR, green: bestG, blue: bestB, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
            ns.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
            return Color(
                hue: Double(h),
                saturation: min(0.86, max(0.46, Double(s) * 1.28)),
                brightness: min(0.90, max(0.58, Double(br) * 1.08))
            )
        }

        let upperLeft = sampleRegion(xRange: 0..<(side / 2 + 2), yRange: 0..<(side / 2 + 1), fallback: AlbumAura.neutral.upperLeft)
        let lowerRight = sampleRegion(xRange: (side / 2 - 1)..<side, yRange: (side / 2 - 1)..<side, fallback: AlbumAura.neutral.lowerRight)
        let result = AlbumAura(upperLeft: upperLeft, lowerRight: lowerRight)
        if cache.count > 64 { cache.removeAll() }
        cache[key] = result
        return result
    }
}

// Ultra-fine procedural monochrome dither to eliminate 8-bit radial gradient banding.
private struct SubtleDitherOverlay: View {
    private static let tile: NSImage? = {
        let side = 128
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        var state: UInt64 = 0x9E3779B97F4A7C15
        for i in stride(from: 0, to: bytes.count, by: 4) {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let v = UInt8(state & 0xFF)
            bytes[i] = v
            bytes[i + 1] = v
            bytes[i + 2] = v
            bytes[i + 3] = 255
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: side * 4,
                  space: cs,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }()

    var body: some View {
        if let tile = Self.tile {
            Image(nsImage: tile)
                .resizable(resizingMode: .tile)
                .opacity(0.032)
                .blendMode(.overlay)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Liquid Glass View Modifiers & Button Styles

extension View {
    func glass(_ radius: CGFloat = 16) -> some View {
        glassPanel(radius: radius)
    }

    func glassPanel(radius: CGFloat = 18) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Color.white.opacity(0.052), in: shape)
            .background(
                LinearGradient(
                    colors: [Color.white.opacity(0.06), Color.white.opacity(0.012), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.22), .white.opacity(0.085), .white.opacity(0.055)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
                .allowsHitTesting(false)
            )
    }

    // Use Capsule(style: .circular) everywhere so macOS strokes clean semicircular caps with zero side slivers.
    func glassPill(active: Bool = false) -> some View {
        let shape = Capsule(style: .circular)
        return background(
            active ? champagne.opacity(0.18) : Color.white.opacity(0.072),
            in: shape
        )
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        active ? champagne.opacity(0.56) : .white.opacity(0.24),
                        active ? champagne.opacity(0.20) : .white.opacity(0.085)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.8
            )
            .allowsHitTesting(false)
        )
    }

    func glassCircle(tinted: Bool = false) -> some View {
        background(
            tinted ? champagne.opacity(0.20) : Color.white.opacity(0.085),
            in: Circle()
        )
        .overlay(
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            tinted ? champagne.opacity(0.52) : .white.opacity(0.24),
                            tinted ? champagne.opacity(0.18) : .white.opacity(0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
                .allowsHitTesting(false)
        )
    }

    func capsuleEdge() -> some View {
        overlay(
            Capsule(style: .circular)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.24), .white.opacity(0.085)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
                .allowsHitTesting(false)
        )
        .clipShape(Capsule(style: .circular))
    }

    func obsidian() -> some View {
        background(
            ZStack {
                LiquidGlassBackdrop(material: .hudWindow, blending: .behindWindow)
                Color(red: 0.095, green: 0.090, blue: 0.125).opacity(0.78)
            }
            .ignoresSafeArea()
        )
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .tint(champagne)
    }
}

struct Press: ButtonStyle {
    var bright = false
    var accent = champagne
    var subdued = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(height: 30)
            .foregroundStyle(!enabled ? silver.opacity(0.6) : bright && !subdued ? ink : .white.opacity(0.94))
            .background(
                bright && enabled
                    ? accent.opacity(subdued ? 0.34 : 0.96)
                    : Color.white.opacity(hovered ? 0.12 : 0.07),
                in: Capsule(style: .circular)
            )
            .capsuleEdge()
            .contentShape(Capsule(style: .circular))
            .onHover { hovered = $0 }
            .animation(reduce ? nil : .easeInOut(duration: 0.12), value: hovered)
            .scaleEffect(configuration.isPressed && !reduce ? 0.96 : 1)
            .animation(reduce ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct GlassIconPress: ButtonStyle {
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(hovered ? 0.07 : 0)
            .scaleEffect(configuration.isPressed && !reduce ? 0.94 : 1)
            .onHover { hovered = $0 }
            .animation(reduce ? nil : .easeOut(duration: 0.13), value: hovered)
            .animation(reduce ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - AudioModel UI Helpers

extension AudioModel {
    var isEnhancedOn: Bool { enhancementEnabled && !bypass }

    // Centralized playback availability shared identically by Stage, Compact, and Menu Bar.
    var canToggleTrack: Bool {
        !deck.catalog.isEmpty && !stopping && !deck.draining && deck.pendingProfile == nil &&
        (!inLibrary || deck.state.loaded)
    }

    var canSkipBack: Bool {
        !deck.saving && !deck.draining && deck.index != nil
    }

    var canSkipForward: Bool {
        !deck.saving && !deck.draining && deck.plan.hasNext
    }

    func toggleEnhancementSwitch() {
        if isEnhancedOn {
            togglePower()
        } else {
            if bypass { compare(false) }
            if !enhancementEnabled { togglePower() }
        }
    }

    var menuSubtitle: String {
        if let selected = deck.selected, inLibrary {
            return selected.artist + (isEnhancedOn ? " · Enhanced" : " · Bypass")
        }
        if failure != nil { return "Audio check needed" }
        if !deck.notice.isEmpty { return deck.notice }
        if !isEnhancedOn { return "Enhancement off" }
        if playing && silent { return "No signal yet" }
        if playing { return String(format: "Enhanced · %g kHz", rate / 1000) }
        return desired ? "Connecting…" : "Ready"
    }

    var deviceIcon: String {
        guard let route else { return "speaker.slash" }
        return route.headphones ? "headphones" : route.bluetooth ? "wave.3.right" : "speaker.wave.2"
    }

    func select(_ preset: Reference) {
        let next = profile(preset)
        if next != tone { edit(next, gesture: UUID()) }
    }
}

// MARK: - Unified Warm-Champagne `On` Toggle Switch

struct EnhancementSwitch: View {
    @ObservedObject var model: AudioModel
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var isOn: Bool { model.isEnhancedOn }

    var body: some View {
        Button {
            withAnimation(reduce ? nil : .spring(response: 0.26, dampingFraction: 0.82)) {
                model.toggleEnhancementSwitch()
            }
        } label: {
            ZStack {
                if isOn {
                    Capsule(style: .circular)
                        .fill(champagne.opacity(0.30))
                        .frame(width: 62, height: 28)
                        .blur(radius: 8)
                        .allowsHitTesting(false)
                }

                Capsule(style: .circular)
                    .fill(
                        isOn
                            ? LinearGradient(
                                colors: [
                                    Color(red: 0.77, green: 0.67, blue: 0.55),
                                    champagneDeep,
                                    champagne
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            : LinearGradient(
                                colors: [Color.white.opacity(0.11), Color.white.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .frame(width: 62, height: 28)
                    .overlay(
                        Capsule(style: .circular)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        isOn ? .white.opacity(0.55) : .white.opacity(0.24),
                                        isOn ? champagne.opacity(0.30) : .white.opacity(0.08)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.85
                            )
                    )

                HStack(spacing: 0) {
                    if isOn {
                        Text("On")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ink.opacity(0.92))
                            .padding(.leading, 11)
                        Spacer(minLength: 0)
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [.white, ivory],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 22, height: 22)
                            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                            .padding(.trailing, 3)
                    } else {
                        Circle()
                            .fill(Color.white.opacity(0.76))
                            .frame(width: 22, height: 22)
                            .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
                            .padding(.leading, 3)
                        Spacer(minLength: 0)
                        Text("Off")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.76))
                            .padding(.trailing, 10)
                    }
                }
                .frame(width: 62, height: 28)
            }
            .brightness(hovered ? 0.04 : 0)
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("Audio Enhancement")
        .accessibilityValue(isOn ? "On" : "Off")
        .help(isOn ? "Turn enhancement off (pure bypass)" : "Turn enhancement on")
    }
}

// MARK: - Headphone Profile Pill (Subdued Silver Status Hierarchy)

struct HeadphoneProfilePill: View {
    @ObservedObject var model: AudioModel
    var compact: Bool = false

    var body: some View {
        let active = model.tone.preset
        let adjusted = model.tone != Tone(preset: active)

        Menu {
            ForEach(Reference.allCases, id: \.self) { preset in
                Button {
                    if preset != active { model.select(preset) }
                } label: {
                    if preset == active {
                        Label(preset.fullName, systemImage: "checkmark")
                    } else {
                        Text(preset.fullName)
                    }
                }
            }
        } label: {
            HStack(spacing: compact ? 5 : 6) {
                Image(systemName: "headphones")
                    .font(.system(size: compact ? 11 : 11.5, weight: .regular))
                    .foregroundStyle(silver.opacity(0.9))
                Text(active.name)
                    .font(.system(size: compact ? 12 : 12.5, weight: .regular))
                    .foregroundStyle(silver)
                    .lineLimit(1)
                    .fixedSize()
                if adjusted {
                    Circle()
                        .fill(champagne.opacity(0.9))
                        .frame(width: 4.5, height: 4.5)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, compact ? 9 : 12)
        .frame(height: 28)
        .glassPill()
        .frame(height: 28)
        .contentShape(Capsule(style: .circular))
        .help("Headphone profile · " + active.fullName + " (" + active.caption + ")")
        .accessibilityLabel("Headphone profile")
        .accessibilityValue(active.fullName)
    }
}

// MARK: - Stream Popover Pill & Failure Banner

struct StreamButton: View {
    @ObservedObject var model: AudioModel
    var allowPopover = true
    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.broadcast.running ? Color.mint : .white.opacity(0.84))
                Text("Stream")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .glassPill(active: model.broadcast.running)
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(GlassIconPress())
        .popover(isPresented: allowPopover ? $presented : .constant(false)) {
            if model.inLibrary {
                VStack(spacing: 14) {
                    Text("AEQ Stream").font(.title3.bold())
                    if model.deck.state.isPlaying {
                        Text("Pause Library playback to stream system Mac audio to iPhone.")
                            .font(.callout)
                            .foregroundStyle(silver)
                            .multilineTextAlignment(.center)
                        Button("Pause Library to Share Audio") { model.toggleTrack() }
                            .buttonStyle(Press(bright: true))
                    } else {
                        Text(model.unsavedTrack ? "Save or restore this track first." : "Waiting for Library playback.")
                            .foregroundStyle(silver)
                    }
                }
                .padding(22)
                .frame(width: 340)
                .obsidian()
            } else {
                StreamPanel(model: model, server: model.broadcast).preferredColorScheme(.dark)
            }
        }
        .help("Stream audio to paired iPhone")
        .accessibilityLabel("Stream")
    }
}

struct CaptureFailure: View {
    @ObservedObject var model: AudioModel

    var body: some View {
        if let failure = model.failure {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(champagne)
                Text(failure)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                    .help(failure)
                Spacer(minLength: 8)
                Button("Retry") { model.retrySystem() }
                    .buttonStyle(Press(bright: true))
                    .disabled(model.stopping)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassPanel(radius: 12)
        }
    }
}

// MARK: - Unified Compact & Menu Bar Mini-Player Building Blocks

struct MiniPlayerArtwork: View {
    @ObservedObject var model: AudioModel
    var side: CGFloat = 50
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let art = model.deck.art {
                Image(nsImage: art).resizable().scaledToFill()
            } else if let song = model.deck.selected?.song {
                CatalogCover(song: song, client: model.deck.client, side: side)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.14, green: 0.15, blue: 0.22), Color(red: 0.08, green: 0.08, blue: 0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: model.deviceIcon)
                        .font(.system(size: side * 0.36, weight: .light))
                        .foregroundStyle(champagne)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.26), .white.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
        .shadow(color: .black.opacity(0.36), radius: 7, y: 3)
    }
}

struct MiniPlayerTrackMeta: View {
    @ObservedObject var model: AudioModel
    var animateLive: Bool = true
    var subtitleOverride: String? = nil

    private var titleText: String {
        model.deck.selected?.title ?? model.route?.title ?? "AEQ Audio"
    }

    private var subtitleText: String {
        if let subtitleOverride { return subtitleOverride }
        if let artist = model.deck.selected?.artist, !artist.isEmpty { return artist }
        return model.menuSubtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(titleText)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.96))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(subtitleText)
                .font(.system(size: 11.5))
                .foregroundStyle(silver)
                .lineLimit(1)
                .truncationMode(.tail)
            CompactWaveformBars(
                meter: model.meter,
                active: model.active,
                animated: animateLive
            )
            .padding(.top, 1)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

struct MiniPlayerTransport: View {
    @ObservedObject var model: AudioModel

    private var isPlaying: Bool { model.inLibrary && model.deck.state.isPlaying }

    var body: some View {
        HStack(spacing: 6) {
            Button { model.skipTrack(-1) } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                    .frame(width: 28, height: 28)
                    .glassCircle()
            }
            .buttonStyle(GlassIconPress())
            .disabled(!model.canSkipBack)
            .opacity(model.canSkipBack ? 1 : 0.42)
            .accessibilityLabel("Previous track")

            Button(action: model.toggleTrack) {
                ZStack {
                    Circle()
                        .fill(champagne.opacity(isPlaying ? 0.28 : 0.16))
                        .frame(width: 44, height: 44)
                        .blur(radius: 7)
                        .allowsHitTesting(false)

                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [ivory, champagne.opacity(0.92)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 36, height: 36)
                        .overlay(
                            Circle()
                                .strokeBorder(.white.opacity(0.70), lineWidth: 0.85)
                        )
                        .shadow(color: champagne.opacity(0.26), radius: 8, y: 2.5)
                        .shadow(color: .black.opacity(0.32), radius: 5, y: 2.5)

                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(ink)
                        .offset(x: isPlaying ? 0 : 1.0)
                }
                .frame(width: 38, height: 38)
            }
            .buttonStyle(GlassIconPress())
            .disabled(!model.canToggleTrack)
            .opacity(model.canToggleTrack ? 1 : 0.45)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")

            Button { model.skipTrack(1) } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                    .frame(width: 28, height: 28)
                    .glassCircle()
            }
            .buttonStyle(GlassIconPress())
            .disabled(!model.canSkipForward)
            .opacity(model.canSkipForward ? 1 : 0.42)
            .accessibilityLabel("Next track")
        }
        .fixedSize()
    }
}

// MARK: - Main Studio Window (B2 Cinema Stage & Compact Liquid Glass)

struct Studio: View {
    static let compactWidth: CGFloat = 528
    static let compactHeight: CGFloat = 76
    static let compactNoticeHeight: CGFloat = 120
    static let compactCornerRadius: CGFloat = 22
    static let expandedHeaderHeight: CGFloat = 52
    static let expandedOffscreenCornerRadius: CGFloat = 16

    @ObservedObject var model: AudioModel
    var allowPopovers: Bool = true
    var renderMode: GlassRenderMode = .liveWindow
    var demoImporterEnabled: Bool = false

    @State var compact: Bool
    @State var showEQ: Bool
    @State var railTab: RailTab
    @State private var railDetail: RailCollectionKey?
    @State private var selectedPlaylistID: String?

    @State private var search = ""
    @State private var showSearch = false
    @State private var badPaste = false
    @State private var showOverflow = false
    @State private var showLibrarySettings = false
    @State private var blindSession: BlindSource?
    @State private var activeBand: Double?
    @State private var readout: String?
    @State private var dialGesture: UUID?
    @FocusState private var focusedFader: String?
    @State private var keyboardFocusedFader: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: AudioModel,
        allowPopovers: Bool = true,
        compact: Bool = false,
        showEQ: Bool = false,
        railTab: RailTab = .upNext,
        selectedPlaylistID: String? = nil,
        renderMode: GlassRenderMode = .liveWindow,
        demoImporterEnabled: Bool = false,
        initialKeyboardFocusFader: String? = nil
    ) {
        self.model = model
        self.allowPopovers = allowPopovers
        self.renderMode = renderMode
        self.demoImporterEnabled = demoImporterEnabled
        _compact = State(initialValue: compact)
        _showEQ = State(initialValue: showEQ)
        _railTab = State(initialValue: railTab)
        _selectedPlaylistID = State(initialValue: selectedPlaylistID)
        _keyboardFocusedFader = State(initialValue: initialKeyboardFocusFader)
    }

    private var animateLive: Bool { renderMode == .liveWindow }
    private var albumAura: AlbumAura {
        let key = model.deck.selected?.song?.id ?? "system"
        return AlbumPalette.aura(for: model.deck.art, key: key)
    }

    private var hasCompactNotice: Bool {
        let hasLibraryAlert = model.parkedDraft || !model.deck.notice.isEmpty || !model.deck.importStatus.isEmpty || (model.inLibrary && model.deck.conflict)
        return model.failure != nil || hasLibraryAlert || model.controlError != nil || model.silent
    }

    var body: some View {
        Group {
            if compact {
                compactCapsule
            } else {
                expandedStage
            }
        }
        .background(
            WindowChromeConfigurator(
                compact: compact,
                compactHeight: hasCompactNotice ? Self.compactNoticeHeight : Self.compactHeight,
                live: renderMode == .liveWindow,
                reduceMotion: reduceMotion
            )
        )
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .tint(champagne)
        .sheet(item: $blindSession) { BlindABView(source: $0) }
        .alert("Cannot read this tuning", isPresented: $badPaste) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Copy the settings from the listening lab first.")
        }
    }

    // MARK: - Tight Chromeless Draggable Compact Mini-Player

    private var compactCapsule: some View {
        let hasNotice = hasCompactNotice
        return VStack(spacing: 6) {
            ZStack {
                if renderMode == .liveWindow {
                    WindowDragHandle()
                }
                HStack(spacing: 8) {
                    // Left: Crisp album art + track title, artist & live subtle waveform
                    HStack(spacing: 10) {
                        MiniPlayerArtwork(model: model, side: 50, cornerRadius: 10)
                        MiniPlayerTrackMeta(model: model, animateLive: animateLive)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)

                    // Center: Tight frosted Prev / Luminous ivory Play-Pause / Next
                    MiniPlayerTransport(model: model)
                        .layoutPriority(2)

                    // Right: Headphone pill + warm champagne On switch + expand button
                    HStack(spacing: 6) {
                        HeadphoneProfilePill(model: model, compact: true)
                        EnhancementSwitch(model: model)
                        Button {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
                                compact = false
                            }
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.86))
                                .frame(width: 28, height: 28)
                                .glassCircle()
                        }
                        .buttonStyle(GlassIconPress())
                        .keyboardShortcut("k")
                        .help("Expand to Studio (⌘K)")
                        .accessibilityLabel("Expand to Studio")
                    }
                    .fixedSize()
                    .layoutPriority(2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .frame(width: Self.compactWidth, height: Self.compactHeight)
            .background(windowGlassShell(cornerRadius: Self.compactCornerRadius, includeAlbumAura: false))
            .clipShape(RoundedRectangle(cornerRadius: Self.compactCornerRadius, style: .continuous))
            .overlay(specularWindowRim(cornerRadius: Self.compactCornerRadius))

            if hasNotice {
                HStack(spacing: 10) {
                    if let failure = model.failure {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(champagne)
                        Text(failure).lineLimit(1)
                        Spacer()
                        Button("Retry") { model.retrySystem() }.buttonStyle(Press(bright: true))
                    } else if model.parkedDraft {
                        Image(systemName: "sparkles").foregroundStyle(champagne)
                        Text("Unsaved track tuning parked.").lineLimit(1)
                        Spacer()
                        Button(model.deck.state.loaded ? "Resume Track" : "Review Track") { model.toggleTrack() }
                            .buttonStyle(Press(bright: true))
                            .disabled(model.stopping)
                    } else if model.inLibrary && model.deck.conflict, let index = model.deck.index {
                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(champagne)
                        Text("Track settings changed elsewhere.").lineLimit(1)
                        Spacer()
                        Button("Reload") { model.chooseTrack(index, play: false, order: model.deck.plan) }
                            .buttonStyle(Press(bright: true))
                            .disabled(model.unsavedTrack)
                    } else if !model.deck.notice.isEmpty {
                        Image(systemName: "info.circle.fill").foregroundStyle(champagne)
                        Text(model.deck.notice).foregroundStyle(champagne).lineLimit(1)
                        Spacer()
                        if model.unsavedTrack {
                            Button("Open EQ") {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
                                    compact = false
                                    showEQ = true
                                }
                            }
                            .buttonStyle(Press(bright: true))
                        }
                    } else if !model.deck.importStatus.isEmpty {
                        Image(systemName: "arrow.down.circle").foregroundStyle(champagne)
                        Text(model.deck.importStatus).foregroundStyle(silver).lineLimit(1)
                        Spacer()
                    } else if let err = model.controlError {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(champagne)
                        Text(err).lineLimit(1)
                    } else if model.silent {
                        Text("Check playback, output and System Audio Recording access.").foregroundStyle(silver)
                    }
                }
                .font(.system(size: 12))
                .padding(.horizontal, 14)
                .frame(width: Self.compactWidth, height: 38)
                .background(windowGlassShell(cornerRadius: 15, includeAlbumAura: false))
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(specularWindowRim(cornerRadius: 15))
            }
        }
        .frame(width: Self.compactWidth, height: hasNotice ? Self.compactNoticeHeight : Self.compactHeight)
        .ignoresSafeArea(.all)
    }

    // MARK: - Expanded Window (B2 Cinema Stage & Queue Rail)

    private var expandedStage: some View {
        VStack(spacing: 0) {
            // Pinned airy top chrome bar — generous breathing space from the top window border, never pushed off-screen.
            topChromeBar
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(2)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.75)

            if hasStageBanners {
                statusBanners
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }

            HStack(spacing: 18) {
                CinemaHeroStage(
                    model: model,
                    compactStage: showEQ,
                    animateLive: animateLive,
                    aura: albumAura,
                    onOpenSettings: { showLibrarySettings = true },
                    onOpenArtist: { song in
                        let primary = AlbumGrouping.primaryArtist(for: song)
                        let artistSongs = model.deck.catalog.compactMap(\.song).filter {
                            AlbumGrouping.matchesArtist(song: $0, artist: primary)
                        }
                        let canonical = AlbumGrouping.displayPrimaryArtist(for: artistSongs, fallback: primary)
                        guard !canonical.isEmpty else { return }
                        let key = RailCollectionKey(
                            id: AlbumGrouping.artistGroupKey(for: song),
                            title: canonical,
                            artist: ""
                        )
                        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88)) {
                            showEQ = false
                            search = ""
                            model.deck.browse = .artists
                            railTab = .albums
                            railDetail = key
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(showEQ ? 0.85 : 1.25)

                Group {
                    if showEQ {
                        soundEQPanel
                            .frame(width: 516)
                            .frame(maxHeight: .infinity)
                            .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    } else {
                        GlassQueueRail(
                            model: model,
                            tab: $railTab,
                            detail: $railDetail,
                            selectedPlaylistID: $selectedPlaylistID,
                            search: $search,
                            showSearch: $showSearch,
                            animateLive: animateLive,
                            demoImporterEnabled: demoImporterEnabled
                        )
                        .frame(minWidth: 374, idealWidth: 396, maxWidth: 424)
                        .frame(maxHeight: .infinity)
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 880, idealWidth: 940, minHeight: 516, idealHeight: 568)
        .background(windowGlassShell(cornerRadius: renderMode == .liveWindow ? 0 : Self.expandedOffscreenCornerRadius, includeAlbumAura: true))
        .clipShape(RoundedRectangle(cornerRadius: renderMode == .liveWindow ? 0 : Self.expandedOffscreenCornerRadius, style: .continuous))
        .overlay {
            if renderMode == .offscreenGlass {
                specularWindowRim(cornerRadius: Self.expandedOffscreenCornerRadius)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var topChromeBar: some View {
        HStack(spacing: 8) {
            if renderMode == .offscreenGlass {
                // Matches native macOS unified-toolbar traffic lights (14pt circles, 9pt gap, x=19, midY=26pt)
                HStack(spacing: 9) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 14, height: 14)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 14, height: 14)
                    Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 14, height: 14)
                }
                .padding(.leading, 1)
            } else {
                Color.clear.frame(width: 72, height: 1)
            }

            Spacer(minLength: 8)

            // Sound controls cluster: Headphone profile (subdued), EQ pill, Enhancement On switch
            HStack(spacing: 7) {
                HeadphoneProfilePill(model: model)

                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
                        showEQ.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(showEQ ? champagne : .white.opacity(0.86))
                        Text("EQ")
                            .font(.system(size: 12.5, weight: showEQ ? .semibold : .medium))
                            .foregroundStyle(showEQ ? champagne : .white.opacity(0.92))
                            .fixedSize()
                        if model.unsavedTrack || model.parkedDraft || model.modified {
                            Circle()
                                .fill(champagne)
                                .frame(width: 4.5, height: 4.5)
                        }
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .glassPill(active: showEQ)
                    .fixedSize()
                    .contentShape(Capsule(style: .circular))
                }
                .buttonStyle(GlassIconPress())
                .keyboardShortcut("e")
                .help(showEQ ? "Hide Sound & EQ (⌘E)" : "Open Sound & EQ (⌘E)")
                .accessibilityLabel("Sound and EQ")
                .accessibilityValue(showEQ ? "Open" : "Collapsed")

                EnhancementSwitch(model: model)
            }
            .fixedSize()

            // Clear visual grouping divider between Sound controls and Output/Window controls
            Rectangle()
                .fill(Color.white.opacity(0.13))
                .frame(width: 0.75, height: 16)
                .padding(.horizontal, 4)

            // Output & Window controls cluster: Stream, Compact, More
            HStack(spacing: 7) {
                StreamButton(model: model, allowPopover: allowPopovers)

                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
                        compact = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                        Text("Compact")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.90))
                            .fixedSize()
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .glassPill()
                    .fixedSize()
                    .contentShape(Capsule(style: .circular))
                }
                .buttonStyle(GlassIconPress())
                .keyboardShortcut("k")
                .help("Switch to Compact mini-player (⌘K)")
                .accessibilityLabel("Compact")

                Button { showOverflow.toggle() } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(silver)
                        .frame(width: 28, height: 28)
                        .glassCircle()
                }
                .buttonStyle(GlassIconPress())
                .help("Library & tuning options")
                .accessibilityLabel("More options")
                .popover(isPresented: allowPopovers ? $showOverflow : .constant(false)) {
                    VStack(alignment: .leading, spacing: 4) {
                        overflowMenuRow("Library Settings…", systemImage: "gearshape") {
                            showOverflow = false
                            showLibrarySettings = true
                        }
                        overflowMenuRow("Add Tracks…", systemImage: "plus") {
                            showOverflow = false
                            model.pickMusic()
                        }
                        .disabled(model.deck.importing || model.deck.client?.localImporter != true)
                        .opacity(model.deck.importing || model.deck.client?.localImporter != true ? 0.45 : 1)

                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 0.75)
                            .padding(.vertical, 4)

                        overflowMenuRow("Paste Tuning", systemImage: "doc.on.clipboard") {
                            showOverflow = false
                            badPaste = !model.pasteTuning(from: .general)
                        }
                        overflowMenuRow("Reset Adjustments", systemImage: "arrow.counterclockwise") {
                            showOverflow = false
                            model.edit(Tone(preset: model.tone.preset), gesture: UUID())
                        }
                    }
                    .padding(10)
                    .frame(width: 220, alignment: .leading)
                    .obsidian()
                }
                .popover(isPresented: allowPopovers ? $showLibrarySettings : .constant(false)) {
                    LibrarySettingsPopover(model: model, presented: $showLibrarySettings)
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .frame(height: Self.expandedHeaderHeight)
    }

    private func overflowMenuRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(champagne.opacity(0.92))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(OverflowRowStyle())
    }

    private var hasStageBanners: Bool {
        model.failure != nil || model.parkedDraft || (model.inLibrary && model.deck.conflict) || model.controlError != nil || model.silent
    }

    @ViewBuilder
    private var statusBanners: some View {
        VStack(spacing: 8) {
            if model.failure != nil {
                CaptureFailure(model: model)
            }
            if model.parkedDraft {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").foregroundStyle(champagne)
                    Text("Unsaved track tuning parked while System audio is active.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Button(model.deck.state.loaded ? "Resume Track" : "Review Track") { model.toggleTrack() }
                        .buttonStyle(Press(bright: true))
                        .disabled(model.stopping)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassPanel(radius: 12)
            }
            if model.inLibrary && model.deck.conflict, let index = model.deck.index {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(champagne)
                    Text("Track settings changed elsewhere.")
                        .font(.system(size: 12.5))
                    Spacer()
                    Button("Reload") { model.chooseTrack(index, play: false, order: model.deck.plan) }
                        .buttonStyle(Press(bright: true))
                        .disabled(model.unsavedTrack)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassPanel(radius: 12)
            }
            if let err = model.controlError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(champagne)
                    Text(err).font(.system(size: 12.5)).textSelection(.enabled)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassPanel(radius: 12)
            }
            if model.silent {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.slash").foregroundStyle(champagne)
                    Text("No audio signal detected. Check playback, output, and System Audio Recording access.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(silver)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassPanel(radius: 12)
            }
        }
    }

    // MARK: - Window Translucent Glass Shell

    private func windowGlassShell(cornerRadius: CGFloat, includeAlbumAura: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            if renderMode == .liveWindow {
                LiquidGlassBackdrop(material: .hudWindow, blending: .behindWindow, cornerRadius: cornerRadius)
            }
            // Smoked dark translucent glass tint
            shape.fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.102, green: 0.095, blue: 0.130).opacity(renderMode == .liveWindow ? 0.60 : 0.78),
                        Color(red: 0.082, green: 0.080, blue: 0.112).opacity(renderMode == .liveWindow ? 0.66 : 0.83)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            // Delicate top sheen
            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.08), Color.clear, Color.black.opacity(0.14)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            // Soft multi-stop eased directional two-tone album color bleed behind the left hero stage
            if includeAlbumAura {
                RadialGradient(
                    stops: [
                        .init(color: albumAura.upperLeft.opacity(0.19), location: 0.0),
                        .init(color: albumAura.upperLeft.opacity(0.14), location: 0.22),
                        .init(color: albumAura.upperLeft.opacity(0.08), location: 0.44),
                        .init(color: albumAura.upperLeft.opacity(0.032), location: 0.68),
                        .init(color: albumAura.upperLeft.opacity(0.008), location: 0.86),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: UnitPoint(x: 0.20, y: 0.32),
                    startRadius: 0,
                    endRadius: 360
                )
                .allowsHitTesting(false)

                RadialGradient(
                    stops: [
                        .init(color: albumAura.lowerRight.opacity(0.18), location: 0.0),
                        .init(color: albumAura.lowerRight.opacity(0.13), location: 0.22),
                        .init(color: albumAura.lowerRight.opacity(0.07), location: 0.45),
                        .init(color: albumAura.lowerRight.opacity(0.028), location: 0.70),
                        .init(color: albumAura.lowerRight.opacity(0.006), location: 0.88),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: UnitPoint(x: 0.35, y: 0.62),
                    startRadius: 0,
                    endRadius: 340
                )
                .allowsHitTesting(false)
            }

            SubtleDitherOverlay()
        }
    }

    private func specularWindowRim(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return shape
            .strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.32), location: 0.0),
                        .init(color: .white.opacity(0.13), location: 0.28),
                        .init(color: .white.opacity(0.08), location: 0.78),
                        .init(color: .white.opacity(0.15), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1.0
            )
            .allowsHitTesting(false)
    }

    // MARK: - On-Demand Sound & EQ Studio Panel (Concept B Liquid Glass)

    private var rate: Double { model.active ? model.effectiveRate : 48000 }
    private var trim: Double { model.tone.trim(rate) }

    private typealias ToneControl = (title: String, key: WritableKeyPath<Tone, Double>, bounds: ClosedRange<Double>)
    private var toneControls: [ToneControl] {
        [
            ("Bass", \.bass, -6...6),
            ("Presence", \.presence, -6...6),
            ("Air", \.air, -6...6),
            ("Width", \.width, 0.5...1.5),
            ("Crossfeed", \.crossfeed, 0...1),
            ("Space", \.space, 0...1),
            ("Boost", \.boost, 0...1)
        ]
    }

    private var eqTierSubtitle: String {
        let base = model.tuningSourceLabel
        return model.modified ? "\(base) · Edited" : base
    }

    private var eqScopePill: some View {
        let headphoneName = model.tone.preset.name
        let hasSongOverride = model.hasSongOverride
        return HStack(spacing: 2) {
            ForEach(EQScope.allCases, id: \.self) { scope in
                let selected = model.eqScope == scope
                let label = scope == .headphoneDefault
                    ? "\(headphoneName) · All Songs"
                    : "This Song · \(headphoneName)"
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86)) {
                        model.switchEQScope(scope)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(label)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white.opacity(0.96) : silver)
                            .lineLimit(1)
                        if scope == .songOverride && hasSongOverride {
                            Circle()
                                .fill(champagne)
                                .frame(width: 4.5, height: 4.5)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .background {
                        if selected {
                            Capsule(style: .circular)
                                .fill(Color.white.opacity(0.16))
                                .overlay(
                                    Capsule(style: .circular)
                                        .strokeBorder(champagne.opacity(0.32), lineWidth: 0.65)
                                )
                        }
                    }
                    .contentShape(Capsule(style: .circular))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.black.opacity(0.24), in: Capsule(style: .circular))
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
        )
    }

    private var soundEQPanel: some View {
        VStack(spacing: 9) {
            // Header: Sound & EQ + active tier subtitle + Tune by Ear + Close
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sound & EQ")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                    Text(eqTierSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(model.modified || model.tuningSource != .factoryBaseline ? champagne : silver)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if !model.inLibrary && model.modified && !model.bypass && model.route != nil {
                    Button {
                        model.saveForCurrentOutput()
                    } label: {
                        Text("Save for Output")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .glassPill()
                    }
                    .buttonStyle(GlassIconPress())
                    .help("Save this tuning for \(model.route?.title ?? "this output") only without changing synced Headphone Defaults")
                }

                let blindAvailable = model.blindSource != nil || demoImporterEnabled
                Button {
                    if let source = model.blindSource { blindSession = source }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(champagne)
                        Text("Tune by Ear")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.94))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .glassPill()
                }
                .buttonStyle(GlassIconPress())
                .disabled(!blindAvailable)
                .opacity(blindAvailable ? 1 : 0.48)
                .help(blindAvailable ? "Compare two tunings blind" : "Start playback to tune by ear")

                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86)) {
                        showEQ = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(silver)
                        .frame(width: 28, height: 28)
                        .glassCircle()
                }
                .buttonStyle(GlassIconPress())
                .help("Close Sound & EQ")
                .accessibilityLabel("Close Sound and EQ")
            }

            // Understated B2 Liquid Glass Two-Tier Scope Selector (Headphone Default vs This Song)
            if model.inLibrary && model.deck.record != nil {
                eqScopePill
            }

            // Interactive Warm-Champagne EQ Curve Card (flexibly scales cleanly from 516pt minHeight up to spacious default)
            VStack(spacing: 6) {
                ResponsePlot(
                    tone: model.tone,
                    rate: rate,
                    trim: trim,
                    bypass: !model.isEnhancedOn,
                    activeBand: activeBand,
                    readout: $readout,
                    edit: { model.edit($0, gesture: $1) }
                )
                .id(model.route?.key)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: model.tone.preset)
                .onDisappear { readout = nil }
                .frame(minHeight: 84, idealHeight: 112, maxHeight: 128)
                .accessibilityLabel("Interactive EQ frequency response")

                HStack(spacing: 8) {
                    if let readout {
                        Text(readout + (!model.isEnhancedOn ? " · Bypassed" : ""))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(champagne)
                            .lineLimit(1)
                    } else if !model.isEnhancedOn {
                        Text("Enhancement off · Pure bypass")
                            .font(.system(size: 11))
                            .foregroundStyle(silver)
                    } else if model.tone.preset != .flat {
                        Text("\(model.tone.preset.name) curve · Drag nodes or faders")
                            .font(.system(size: 11))
                            .foregroundStyle(silver.opacity(0.88))
                            .lineLimit(1)
                    } else {
                        Text("Drag nodes or adjust faders · Double-click to reset")
                            .font(.system(size: 11))
                            .foregroundStyle(silver.opacity(0.88))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    PeakStrip(meter: model.meter)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.75)
            )

            // 8 Vertical Frosted Glass Precision Faders (all 7 tone/effect controls + Output Gain)
            HStack(spacing: 3) {
                let baseline = model.saved ?? Tone(preset: model.tone.preset)
                ForEach(toneControls, id: \.title) { control in
                    let isUnsavedBand = abs(model.tone[keyPath: control.key] - baseline[keyPath: control.key]) > 0.001
                    VerticalGlassFader(
                        title: control.title,
                        value: Binding(
                            get: { model.tone[keyPath: control.key] },
                            set: { nextVal in
                                var next = model.tone
                                next[keyPath: control.key] = nextVal
                                if next != model.tone {
                                    model.edit(next, gesture: dialGesture ?? UUID())
                                }
                            }
                        ),
                        neutral: Tone()[keyPath: control.key],
                        isUnsaved: isUnsavedBand,
                        bounds: control.bounds,
                        gesture: $dialGesture,
                        focusedFader: $focusedFader,
                        keyboardFocusedFader: $keyboardFocusedFader
                    )
                    .onHover { inside in
                        let hz: Double? = control.key == \.bass ? 68 : control.key == \.presence ? 2600 : control.key == \.air ? 10000 : nil
                        activeBand = inside ? hz : nil
                    }
                }

                if model.inLibrary {
                    let gainBaseline: Double = {
                        if model.eqScope == .songOverride {
                            return model.resolvedEQ(for: model.tone.preset).effectiveGain
                        }
                        return model.headphoneDefaults[model.tone.preset]?.gain ?? 0.0
                    }()
                    let gainUnsaved = abs(model.activeEditableGain - gainBaseline) > 0.001
                    VerticalGlassFader(
                        title: "Gain",
                        value: Binding(
                            get: { model.activeEditableGain },
                            set: { model.adjustGain($0) }
                        ),
                        neutral: gainBaseline,
                        isUnsaved: gainUnsaved,
                        bounds: -24...0,
                        gesture: $dialGesture,
                        focusedFader: $focusedFader,
                        keyboardFocusedFader: $keyboardFocusedFader
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 116, idealHeight: 140, maxHeight: 150)

            // Save-state and scope reset footer
            eqFooter
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel(radius: 18)
    }

    private var eqFooter: some View {
        let expected = model.revision
        let hasHistory = model.modified || model.undoState != nil || model.canRedo
        // Match AudioModel.remember(_:) — saving is allowed whenever !model.bypass (even when enhancement is off).
        let canSave = model.modified && !model.bypass && model.route != nil && !model.deck.saving && (!model.inLibrary || model.deck.record != nil || model.eqScope == .headphoneDefault)
        let saveHelp: String = {
            if !model.modified { return "No unsaved changes" }
            if model.bypass { return "Turn enhancement On to save" }
            if model.inLibrary && model.eqScope == .songOverride { return "Save for This Song" }
            return "Save for \(model.tone.preset.name)"
        }()

        // Honest save-state label derived directly from model.lastTuningAction (never guessed from history alone).
        let statusLabel: String = {
            if model.modified { return "Unsaved changes" }
            if model.previewEnded { return "Output changed · preview ended" }
            switch model.lastTuningAction {
            case .restore:
                return model.saved != nil ? "Restored to saved" : "Restored to Flat"
            case .undo:
                return model.saved != nil ? "Change undone" : "Back to default"
            case .redo, .edit, .save, .none:
                if model.hasSongOverride && model.eqScope == .songOverride { return "Saved for song" }
                if model.hasHeadphoneDefault { return "Saved default" }
                if model.saved != nil { return model.inLibrary ? "In sync" : "Saved" }
                return "Flat · default"
            }
        }()

        return HStack(spacing: 6) {
            if model.modified {
                Text(statusLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(champagne)
                    .lineLimit(1)
            } else if (model.saved != nil || model.hasHeadphoneDefault) && model.lastTuningAction != .undo && !model.previewEnded {
                Label(statusLabel, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(champagne.opacity(0.92))
                    .lineLimit(1)
            } else {
                Text(statusLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(silver)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if hasHistory {
                // Keep all four slots fixed across state changes so a second click on Undo/Restore can never trigger Save.
                Button { model.undoPreview() } label: {
                    Text("Undo").frame(width: 44, height: 26)
                }
                .buttonStyle(SubtleGlassAction(fixedSlot: true))
                .disabled(model.undoState == nil)
                .opacity(model.undoState == nil ? 0.36 : 1)

                Button { model.redoPreview() } label: {
                    Text("Redo").frame(width: 44, height: 26)
                }
                .buttonStyle(SubtleGlassAction(fixedSlot: true))
                .disabled(!model.canRedo)
                .opacity(model.canRedo ? 1 : 0.36)

                Button { model.restore() } label: {
                    Text("Restore").frame(width: 58, height: 26)
                }
                .buttonStyle(SubtleGlassAction(fixedSlot: true))
                .disabled(!model.modified)
                .opacity(model.modified ? 1 : 0.36)

                Button {
                    model.remember(expected)
                } label: {
                    Text("Save")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(canSave ? ink : silver)
                        .frame(width: 52, height: 26)
                        .background(canSave ? champagne : Color.white.opacity(0.06), in: Capsule(style: .circular))
                        .overlay(Capsule(style: .circular).strokeBorder(canSave ? .clear : Color.white.opacity(0.12), lineWidth: 0.7))
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.42)
                .help(saveHelp)
            } else {
                if model.routeLevelCapped {
                    Button("Apply full level") {
                        model.applySavedRouteTuning()
                    }
                    .buttonStyle(SubtleGlassAction())
                    .help("Apply the full saved volume/Boost for this output")
                } else if !model.inLibrary && model.tuningSource == .outputRoute && model.hasHeadphoneDefault {
                    Button("Use \(model.tone.preset.name) Default") {
                        model.useHeadphoneDefaultForCurrentOutput()
                    }
                    .buttonStyle(SubtleGlassAction())
                    .help("Clear per-output tuning and use synced \(model.tone.preset.name) default")
                } else if model.inLibrary && model.hasSongOverride {
                    Button("Use \(model.tone.preset.name) Default") {
                        model.clearSongOverride()
                    }
                    .buttonStyle(SubtleGlassAction())
                    .help("Clear custom song override and inherit \(model.tone.preset.name) default")
                } else if model.hasHeadphoneDefault && model.eqScope == .headphoneDefault {
                    Button("Factory") {
                        model.resetHeadphoneDefault()
                    }
                    .buttonStyle(SubtleGlassAction())
                    .help("Reset \(model.tone.preset.name) default to factory baseline")
                } else if let previous = model.replacedProfile {
                    Button("Undo save") { model.undoSave(expected) }
                        .buttonStyle(SubtleGlassAction())
                        .help("Reinstate saved " + previous.preset.name + " profile")
                }

                Text(String(format: "%.0f kHz", rate / 1000))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(silver.opacity(0.78))
            }
        }
        .frame(height: 28)
    }
}

private struct OverflowRowStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.14 : hovered ? 0.085 : 0))
            )
            .onHover { hovered = $0 }
    }
}

private struct SubtleGlassAction: ButtonStyle {
    var fixedSlot = false
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, fixedSlot ? 4 : 10)
            .frame(height: 26)
            .background(
                Color.white.opacity(configuration.isPressed ? 0.16 : hovered ? 0.11 : 0.06),
                in: Capsule(style: .circular)
            )
            .overlay(Capsule(style: .circular).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7))
            .contentShape(Capsule(style: .circular))
            .onHover { hovered = $0 }
    }
}

// Unified EQ dB formatting across faders, curve callouts, and footer readouts without masking non-quarter values.
func formatEQDB(_ value: Double) -> String {
    if abs(value) < 0.005 { return "0.0 dB" }
    let sign = value > 0 ? "+" : "−"
    let mag = abs(value)
    if abs(mag * 2 - (mag * 2).rounded()) < 0.005 {
        return String(format: "%@%.1f dB", sign, mag)
    }
    return String(format: "%@%.2f dB", sign, mag)
}

// MARK: - Vertical Frosted Glass Precision Fader

private struct VerticalGlassFader: View {
    let title: String
    @Binding var value: Double
    let neutral: Double
    let isUnsaved: Bool
    let bounds: ClosedRange<Double>
    @Binding var gesture: UUID?
    var focusedFader: FocusState<String?>.Binding
    @Binding var keyboardFocusedFader: String?

    @State private var hovering = false
    @State private var pointerInteracting = false

    private var isPercent: Bool { bounds.lowerBound >= 0 }
    private var step: Double { isPercent ? 0.01 : 0.25 }
    private var isEdited: Bool { abs(value - neutral) > 0.001 }

    private var formattedValue: String {
        isPercent ? String(format: "%.0f%%", value * 100) : formatEQDB(value)
    }

    private func update(_ next: Double) {
        let rounded = (next / step).rounded() * step
        value = abs(rounded) < 0.0001 ? 0 : min(bounds.upperBound, max(bounds.lowerBound, rounded))
    }

    var body: some View {
        let showFocusGlow = keyboardFocusedFader == title
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: isUnsaved ? .semibold : .medium))
                .foregroundStyle(isUnsaved ? champagne : .white.opacity(0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            GeometryReader { geo in
                let trackHeight = max(1, geo.size.height - 14)
                let span = bounds.upperBound - bounds.lowerBound
                let norm = (value - bounds.lowerBound) / span
                let neutralNorm = (neutral - bounds.lowerBound) / span
                let thumbY = 7 + (1 - norm) * trackHeight
                let neutralY = 7 + (1 - neutralNorm) * trackHeight
                let centerX = geo.size.width / 2

                ZStack {
                    Canvas { context, size in
                        let cx = size.width / 2
                        for i in 0...8 {
                            let y = 7 + trackHeight * CGFloat(i) / 8.0
                            let major = i % 2 == 0
                            let w: CGFloat = major ? 5.5 : 3.2
                            let alpha = major ? 0.26 : 0.14
                            let leftTick = CGRect(x: cx - 8 - w, y: y - 0.5, width: w, height: 1)
                            let rightTick = CGRect(x: cx + 8, y: y - 0.5, width: w, height: 1)
                            context.fill(Path(leftTick), with: .color(.white.opacity(alpha)))
                            context.fill(Path(rightTick), with: .color(.white.opacity(alpha)))
                        }
                    }

                    Capsule(style: .circular)
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 4, height: trackHeight)
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                        )

                    let fillTop = min(thumbY, neutralY)
                    let fillHeight = max(0, abs(thumbY - neutralY))
                    if fillHeight > 0.5 {
                        Capsule(style: .circular)
                            .fill(
                                LinearGradient(
                                    colors: [champagne, champagneDeep.opacity(0.85)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 4, height: fillHeight)
                            .position(x: centerX, y: fillTop + fillHeight / 2)
                    }

                    // Translucent frosted glass thumb pill — keyboard focus rings only the thumb, never boxing the column.
                    ZStack {
                        if showFocusGlow {
                            Capsule(style: .circular)
                                .strokeBorder(champagne, lineWidth: 1.8)
                                .frame(width: 31, height: 17)
                                .shadow(color: champagne.opacity(0.65), radius: 6)
                        }
                        Capsule(style: .circular)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(hovering || showFocusGlow ? 0.46 : 0.34),
                                        Color.white.opacity(0.18)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 26, height: 12)
                            .overlay(
                                Capsule(style: .circular)
                                    .strokeBorder(
                                        LinearGradient(colors: [.white.opacity(0.70), .white.opacity(0.22)], startPoint: .top, endPoint: .bottom),
                                        lineWidth: 0.85
                                    )
                            )
                            .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                    }
                    .position(x: centerX, y: thumbY)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            pointerInteracting = true
                            keyboardFocusedFader = nil
                            if gesture == nil { gesture = UUID() }
                            let ratio = 1 - (drag.location.y - 7) / trackHeight
                            let clamped = min(1, max(0, ratio))
                            update(bounds.lowerBound + clamped * span)
                        }
                        .onEnded { _ in
                            gesture = nil
                            DispatchQueue.main.async { pointerInteracting = false }
                        }
                )
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    pointerInteracting = true
                    keyboardFocusedFader = nil
                    value = neutral
                    DispatchQueue.main.async { pointerInteracting = false }
                })
                .onDisappear { gesture = nil }
            }
            .frame(minHeight: 74, idealHeight: 96, maxHeight: 102)

            Text(formattedValue)
                .font(.system(size: 10.5, weight: isEdited ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(isEdited ? champagne : silver)
                .lineLimit(1)
                .minimumScaleFactor(0.88)
                .onTapGesture(count: 2) { value = neutral }
                .help("Double-click to reset " + title)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.045 : 0))
        )
        .focusable()
        .focusEffectDisabled()
        .focused(focusedFader, equals: title)
        .onChange(of: focusedFader.wrappedValue) { _, active in
            if active == title {
                if !pointerInteracting { keyboardFocusedFader = title }
            } else if keyboardFocusedFader == title {
                keyboardFocusedFader = nil
            }
        }
        .onHover { hovering = $0 }
        .onMoveCommand { direction in
            keyboardFocusedFader = title
            if direction == .left || direction == .down { update(value - step) }
            if direction == .right || direction == .up { update(value + step) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(formattedValue)
        .accessibilityAdjustableAction {
            keyboardFocusedFader = title
            update(value + ($0 == .increment ? step : -step))
        }
        .accessibilityAction(named: "Reset") { value = neutral }
        .contextMenu { Button("Reset " + title) { value = neutral } }
    }
}

// MARK: - Peak Output Meter

private struct PeakStrip: View {
    @ObservedObject var meter: LevelMeter

    var body: some View {
        let db = max(-60, 20 * log10(max(0.001, meter.level)))
        HStack(spacing: 6) {
            Text("OUT")
                .font(.system(size: 9.5, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(silver.opacity(0.85))
            Canvas { context, _ in
                for i in 0..<20 {
                    let rect = CGRect(x: Double(i * 4), y: 0, width: 2.2, height: 7)
                    let lit = Double(i) < (db + 60) * 20 / 60
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 1),
                        with: .color(lit ? champagne : .white.opacity(0.16))
                    )
                }
            }
            .frame(width: 78, height: 7)
            Text(db <= -60 ? "— dBFS" : String(format: "%.1f dBFS", roundedDB(db, threshold: 0.05)).replacingOccurrences(of: "-", with: "−"))
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(silver)
                .frame(width: 60, alignment: .trailing)
        }
    }
}

// MARK: - Luminous Warm-Champagne Interactive EQ Curve Plot

private struct ResponsePlot: View {
    let tone: Tone
    let rate, trim: Double
    let bypass: Bool
    let activeBand: Double?
    @Binding var readout: String?
    let edit: (Tone, UUID) -> Void

    @State private var hovered: Double?
    @State private var drag: (frequency: Double, initial: Double, scale: Double, id: UUID)?

    // Place Bass handle at 68 Hz on the low-shelf plateau (where shelf reaches ~90% gain vs 50% at 120 Hz corner).
    private let bands: [(String, Double, WritableKeyPath<Tone, Double>)] = [
        ("Bass", 68, \.bass),
        ("Presence", 2600, \.presence),
        ("Air", 10000, \.air)
    ]

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let leftPad: Double = 30
            let rightPad: Double = 22
            let topPad: Double = 10
            let bottomPad: Double = 22
            let w = max(1, size.width - leftPad - rightPad)
            let h = max(1, size.height - topPad - bottomPad)
            let topHz = min(20000, rate * 0.49)
            let values = (0...240).map { tone.response(20 * pow(topHz / 20, Double($0) / 240), rate: rate) }

            let base = Tone(preset: tone.preset)
            let baseTrim = base.trim(rate)
            let showBase = !bypass && tone.preset != .flat && (tone.bass != 0 || tone.presence != 0 || tone.air != 0)
            let referenceValues = showBase
                ? (0...240).map { base.response(20 * pow(topHz / 20, Double($0) / 240), rate: rate) - baseTrim + trim }
                : []
            let extent = 9.0
            let scale = h / (2 * extent + 1)
            let x = { (hz: Double) in leftPad + w * log(hz / 20) / log(topHz / 20) }
            let y = { (db: Double) in topPad + h / 2 - (db - trim) * scale }

            Canvas { context, _ in
                func label(_ text: String) -> Text {
                    Text(text.replacingOccurrences(of: "-", with: "−"))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(silver.opacity(0.8))
                }
                func horizontal(_ db: Double) -> Path {
                    Path { p in
                        p.move(to: CGPoint(x: leftPad, y: y(db)))
                        p.addLine(to: CGPoint(x: leftPad + w, y: y(db)))
                    }
                }
                for db in [-6.0, 0.0, 6.0] {
                    context.stroke(
                        horizontal(trim + db),
                        with: .color(.white.opacity(db == 0 ? 0.18 : 0.08)),
                        lineWidth: 0.7
                    )
                    context.draw(
                        label(db > 0 ? "+\(Int(db))" : "\(Int(db))"),
                        at: CGPoint(x: leftPad - 6, y: y(trim + db)),
                        anchor: .trailing
                    )
                }
                let labeled: Set<Int> = [20, 100, 1000, 5000, 10000, 20000]
                for f in [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] where Double(f) <= topHz {
                    let u = x(Double(f))
                    var line = Path()
                    line.move(to: CGPoint(x: u, y: topPad))
                    line.addLine(to: CGPoint(x: u, y: topPad + h))
                    context.stroke(line, with: .color(.white.opacity(labeled.contains(f) ? 0.085 : 0.04)), lineWidth: 0.7)
                    if labeled.contains(f) {
                        let text: String
                        if f >= 1000 { text = "\(f / 1000) kHz" }
                        else if f == 20 { text = "20 Hz" }
                        else { text = "\(f) Hz" }
                        context.draw(label(text), at: CGPoint(x: u, y: topPad + h + 11))
                    }
                }

                var trace = Path()
                for (i, db) in values.enumerated() {
                    let point = CGPoint(x: leftPad + w * Double(i) / 240, y: y(db))
                    if i == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
                }

                var area = trace
                area.addLine(to: CGPoint(x: leftPad + w, y: topPad + h))
                area.addLine(to: CGPoint(x: leftPad, y: topPad + h))
                area.closeSubpath()

                let washAlpha = bypass ? 0.06 : 0.24
                let gradient = Gradient(colors: [
                    champagne.opacity(washAlpha),
                    champagneDeep.opacity(washAlpha * 0.35),
                    Color.clear
                ])
                context.fill(
                    area,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: 0, y: topPad),
                        endPoint: CGPoint(x: 0, y: topPad + h)
                    )
                )

                if showBase {
                    var reference = Path()
                    for (i, db) in referenceValues.enumerated() {
                        let point = CGPoint(x: leftPad + w * Double(i) / 240, y: y(db))
                        if i == 0 { reference.move(to: point) } else { reference.addLine(to: point) }
                    }
                    context.stroke(
                        reference,
                        with: .color(champagne.opacity(0.45)),
                        style: StrokeStyle(lineWidth: 1.0, dash: [3, 4])
                    )
                }

                if !bypass {
                    context.drawLayer { halo in
                        halo.addFilter(.blur(radius: 5.5))
                        halo.stroke(trace, with: .color(champagne.opacity(0.42)), lineWidth: 4.2)
                    }
                }
                context.stroke(
                    trace,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(bypass ? 0.45 : 0.92),
                            champagne.opacity(bypass ? 0.45 : 1.0),
                            ivory.opacity(bypass ? 0.45 : 0.95)
                        ]),
                        startPoint: CGPoint(x: leftPad, y: 0),
                        endPoint: CGPoint(x: leftPad + w, y: 0)
                    ),
                    lineWidth: 2.2
                )
            }
            .id(tone.preset)

            ForEach(bands, id: \.1) { name, hz, key in
                if hz < topHz {
                    handle(
                        name,
                        hz,
                        key,
                        x: x(hz),
                        y: y(tone.response(hz, rate: rate)),
                        scale: scale,
                        plotHeight: h,
                        topPad: topPad
                    )
                }
            }
        }
        .coordinateSpace(name: "response")
    }

    private func handle(
        _ name: String,
        _ hz: Double,
        _ key: WritableKeyPath<Tone, Double>,
        x: Double,
        y: Double,
        scale: Double,
        plotHeight: Double,
        topPad: Double
    ) -> some View {
        let active = (drag?.frequency ?? hovered ?? activeBand) == hz
        let value = tone[keyPath: key]
        let tagY = y < topPad + 28 ? y + 20 : y - 20
        return ZStack {
            if active {
                Text("\(name) \(formatEQDB(value))")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ink)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(champagne, in: Capsule(style: .circular))
                    .fixedSize()
                    .position(x: max(56, min(x, 420)), y: tagY)
                    .allowsHitTesting(false)
            }

            ZStack {
                Circle()
                    .fill(champagne.opacity(active ? 0.34 : 0.16))
                    .frame(width: active ? 24 : 18, height: active ? 24 : 18)
                    .blur(radius: 3)
                    .allowsHitTesting(false)

                Circle()
                    .fill(ivory)
                    .overlay(
                        Circle()
                            .strokeBorder(champagne.opacity(bypass ? 0.55 : 0.95), lineWidth: active ? 2.2 : 1.6)
                    )
                    .frame(width: active ? 11.5 : 9.5, height: active ? 11.5 : 9.5)
                    .shadow(color: champagne.opacity(0.65), radius: 5)
            }
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
            .onHover { inside in
                hovered = inside ? hz : nil
                if drag == nil {
                    let frequency = hz < 1000 ? "\(Int(hz)) Hz" : String(format: "%g kHz", hz / 1000)
                    readout = inside ? "\(name) \(formatEQDB(value)) at \(frequency)" : nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("response"))
                    .onChanged { event in
                        // Air shelf sits near half-gain at 10 kHz; Bass at 68 Hz and Presence bell at 2.6 kHz are near full gain.
                        if drag == nil {
                            let factor = key == \.air ? 0.5 : 0.9
                            drag = (hz, value, scale * factor, UUID())
                        }
                        guard let drag, drag.frequency == hz else { return }
                        let raw = drag.initial - event.translation.height / drag.scale
                        let stepped = (raw * 4).rounded() / 4
                        let next = stepped == 0 ? 0 : min(6, max(-6, stepped))
                        let frequency = hz < 1000 ? "\(Int(hz)) Hz" : String(format: "%g kHz", hz / 1000)
                        var changed = tone
                        changed[keyPath: key] = next
                        readout = "\(name) \(formatEQDB(next)) at \(frequency)"
                        if value != next { edit(changed, drag.id) }
                    }
                    .onEnded { _ in
                        drag = nil
                        readout = nil
                    }
            )
            .onTapGesture(count: 2) {
                var changed = tone
                changed[keyPath: key] = 0
                edit(changed, UUID())
            }
            .help("Drag vertically to adjust " + name + ". Double-click to reset.")
            .accessibilityHidden(true)
            .position(x: x, y: y)
        }
    }
}

extension AudioModel {
    @discardableResult
    func pasteTuning(from board: NSPasteboard) -> Bool {
        guard let raw = board.string(forType: .string), let tone = Tone.pasted(raw) else { return false }
        edit(tone, source: "Pasted tuning")
        return true
    }
}
