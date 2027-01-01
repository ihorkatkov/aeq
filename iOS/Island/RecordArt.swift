import SwiftUI

/// A stylized record label, never a measurement of the audio. The same title
/// generates the same contours in the library, Now Playing and Live Activity.
struct RecordArt: View {
    let seed: String
    var size: CGFloat = 38

    private struct Groove: Shape {
        let harmonics: Int
        let phase: Double

        func path(in rect: CGRect) -> Path {
            let radius = min(rect.width, rect.height) / 2
            var ring = Path()
            let steps = max(96, Int(radius * 4))
            for step in 0..<steps {
                let t = Double(step) * 2 * .pi / Double(steps)
                let envelope = 0.88 + 0.09 * sin(Double(harmonics) * t + phase) + 0.03 * cos(t * 3)
                let point = CGPoint(x: rect.midX + cos(t) * radius * envelope,
                                    y: rect.midY + sin(t) * radius * envelope)
                if step == 0 { ring.move(to: point) } else { ring.addLine(to: point) }
            }
            ring.closeSubpath()
            return ring
        }
    }

    var body: some View {
        let key = seed.utf8.reduce(0) { ($0 * 31 + Int($1)) % 65521 }
        let palette = [(0.48, 0.57), (0.72, 0.80), (0.02, 0.96), (0.55, 0.45),
                       (0.62, 0.74), (0.94, 0.035), (0.065, 0.015), (0.75, 0.91)]
        let swatch = (key ^ (key >> 3) ^ (key >> 5)) % palette.count
        let hues = seed == "AEQ Stream" ? (0.56, 0.73) : palette[swatch]
        let accent = Color(hue: hues.0, saturation: 0.34, brightness: 0.91)
        let highlight = Color(hue: hues.1, saturation: 0.28, brightness: 0.96)
        let angle = Double(key % 12) * 30
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22).fill(.linearGradient(
                colors: [highlight, accent, .black], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(.angularGradient(colors: [.black, accent.opacity(0.7), .black, .black, highlight.opacity(0.47), .black],
                center: .center, startAngle: .degrees(angle), endAngle: .degrees(angle + 360))).padding(size * 0.05)
            if size > 100 {
                Canvas { context, canvas in
                    for groove in 0..<32 {
                        let inset = canvas.width * (0.055 + 0.009 * Double(groove))
                        let ring = CGRect(origin: .zero, size: canvas).insetBy(dx: inset, dy: inset)
                        context.stroke(Path(ellipseIn: ring), with: .color(.white.opacity(groove % 8 == 0 ? 0.2 : 0.09)),
                                       lineWidth: 0.55)
                    }
                }
            }
            ForEach(0..<4) { index in
                Groove(harmonics: 3 + key % 5, phase: Double(index) * 0.54 + Double(key % 7))
                    .stroke(.white.opacity(0.35), lineWidth: max(0.5, size / 90))
                    .padding(size * (0.08 + Double(index) * 0.059))
            }
            Circle().fill(highlight).frame(width: size * 0.30)
            Circle().fill(.black).frame(width: size * 0.08)
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
