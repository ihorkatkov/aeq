import SwiftUI

struct BlindSource: Identifiable {
    let id = UUID()
    let base: PhoneTone
    let rate: Double
    let library: Bool
    let valid: () -> Bool
    let playback: () -> UUID?
    let resume: () -> Void
    let progress: () -> UInt64
    let preview: (BlindPreview?) -> Void
    let commit: @MainActor (PhoneTone) async -> Bool

    @MainActor func save(_ tone: PhoneTone) async -> Bool {
        guard tone.valid, !tone.bypass, tone.reference == base.reference, valid() else { return false }
        return await commit(tone)
    }
}

struct BlindButton: View {
    let source: () -> BlindSource?
    @State private var session: BlindSource?

    var body: some View {
        let enabled = source() != nil
        Button { session = source() } label: {
            Label("Tune by Ear", systemImage: "ear").font(.callout.weight(.medium))
                .foregroundStyle(Color.cyan).padding(.horizontal, 12).padding(.vertical, 7)
                .background(.cyan.opacity(0.09), in: Capsule())
            #if os(iOS)
            .frame(minHeight: 44).contentShape(Rectangle())
            #endif
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.55)
            .help(enabled ? "Compare two tunings" : "Start playback to tune by ear")
            .sheet(item: $session) { BlindABView(source: $0) }
    }
}

struct BlindABView: View {
    let source: BlindSource
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var session: BlindAB?
    @State private var boost = false
    @State private var space = false
    @State private var saving = false
    @State private var saveFailed = false
    @State private var side = BlindAB.Side.a
    @State private var interrupted = false
    @State private var request: UInt32 = 0
    @State private var credited = 0.0
    @State private var lastSound = 0.0
    @State private var generation: UUID?
    @State private var paused = false
    @State private var confirming = false
    @State private var stale = false
    @State private var quiet = false
    private let tint = Color(red: 0.53, green: 0.86, blue: 1)

    init(source: BlindSource, sample: BlindAB? = nil) {
        self.source = source
        _session = State(initialValue: sample)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "ear").foregroundStyle(tint)
                Text("Tune by Ear").font(.title2.bold())
                Spacer()
                Button {
                    if (session?.index ?? 0) > 0 && !interrupted && !stale { confirming = true }
                    else { dismiss() }
                } label: {
                    Image(systemName: "xmark").font(.body.bold()).frame(width: 44, height: 44)
                        .background(.white.opacity(0.09), in: Circle())
                }.accessibilityLabel("Close").keyboardShortcut(.cancelAction)
            }
            .padding(.bottom, 14)
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RadialGradient(colors: [Color(red: 0.09, green: 0.15, blue: 0.21), Color(white: 0.023)],
                                   center: .topLeading, startRadius: 0, endRadius: 520).ignoresSafeArea())
        .preferredColorScheme(.dark).foregroundStyle(.white).buttonStyle(.plain)
        #if os(macOS)
        .frame(width: 540, height: 556)
        #endif
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { break }
                tick()
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled((session?.index ?? 0) > 0 && !interrupted)
        .confirmationDialog("Discard this tuning session?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Discard session", role: .destructive) { dismiss() }
            Button("Keep tuning", role: .cancel) {}
        }
        .onChange(of: phase) { _, value in
            if value == .background && session?.finished == false {
                source.preview(nil)
                paused = true
            }
        }
        .onDisappear { source.preview(nil) }
    }

    @ViewBuilder private var content: some View {
        if interrupted {
            VStack(spacing: 18) {
                Text("The track, output or tuning changed. Close and start again to use the new sound.").multilineTextAlignment(.center)
                primary("Close") { dismiss() }
            }
        } else if paused {
            VStack(spacing: 18) {
                Text("Playback paused").font(.title2.bold())
                primary("Resume listening") { source.resume() }
            }
        } else if let session {
            if session.finished { result(session) } else { round(session) }
        } else {
            VStack(spacing: 22) {
                Image(systemName: "waveform").font(.system(size: 46)).foregroundStyle(tint)
                Text(source.base.reference.fullName).font(.title.bold())
                Text("Compare two sounds for 12 rounds, then check your choice three times. Listen to each side for 1.5 seconds before voting.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Toggle("Include Space", isOn: $space).toggleStyle(.switch).tint(tint)
                Toggle("Include Boost", isOn: $boost).toggleStyle(.switch).tint(tint)
                if boost { Text("Boost can increase playback volume after saving.").font(.footnote) }
                primary("Start listening") {
                    session = BlindAB(base: source.base, boost: boost, space: space)
                    play(session?.first ?? .a, configure: true)
                }
            }
        }
    }

    private func round(_ game: BlindAB) -> some View {
        VStack(spacing: 20) {
            HStack {
                Text(game.checking ? "Verification \(game.index - 11) of 3" : "Round \(game.index + 1) of 12")
                    .font(.subheadline.bold()).monospacedDigit().foregroundStyle(tint)
                    .padding(.horizontal, 13).padding(.vertical, 7).background(tint.opacity(0.11), in: Capsule())
                Spacer()
                Label(source.base.reference.fullName, systemImage: "headphones")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                ForEach(0..<15) { i in
                    if i == 12 { Color.clear.frame(width: 6, height: 4) }
                    Capsule().fill(i < game.index ? tint : i == game.index ? .white : .white.opacity(0.17))
                        .frame(height: 4)
                }
            }
            HStack(spacing: 14) {
                card(.a, game.secondsA).shortcut("a")
                card(.b, game.secondsB).shortcut("b")
            }
            Text(prompt(game))
                .font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            Group {
                #if os(macOS)
                HStack(spacing: 10) {
                    voteButton("Prefer A", .a).shortcut("1")
                    voteButton("No difference", nil).shortcut("2")
                    voteButton("Prefer B", .b).shortcut("3")
                }
                #else
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        voteButton("Prefer A", .a)
                        voteButton("Prefer B", .b)
                    }
                    voteButton("No difference", nil)
                }
                #endif
            }.disabled(!game.ready && !game.equivalent).opacity(game.ready || game.equivalent ? 1 : 0.48)
            #if os(macOS)
            HStack(spacing: 18) {
                Text("A / B  Select")
                Button("Space  Switch") { play(side == .a ? .b : .a) }
                    .keyboardShortcut(.space, modifiers: []).foregroundStyle(tint)
                Text("1 / 2 / 3  Vote")
            }.font(.callout).foregroundStyle(.secondary)
            #endif
        }
    }

    private func prompt(_ game: BlindAB) -> String {
        if game.equivalent { return "Same output. Try a different stereo clip or choose No difference." }
        if game.ready { return "Which sound do you prefer?" }
        if quiet { return "Waiting for audio…" }
        if side == .a && game.secondsA >= BlindAB.minimum { return "Now try B" }
        if side == .b && game.secondsB >= BlindAB.minimum { return "Now try A" }
        return side == .a ? "Keep listening to A" : "Keep listening to B"
    }

    private func card(_ value: BlindAB.Side, _ seconds: Double) -> some View {
        let active = side == value
        let name = value == .a ? "A" : "B"
        return Button { play(value) } label: {
            VStack(spacing: 17) {
                ZStack {
                    Circle().stroke(.white.opacity(0.12), lineWidth: 3)
                    Circle().trim(from: 0, to: seconds / BlindAB.minimum)
                        .stroke(active ? tint : .white.opacity(0.55), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(name).font(.system(size: 40, weight: .medium, design: .rounded))
                }.frame(width: 86, height: 86)
                Label(active ? (quiet ? "Waiting" : "Listening") : (seconds >= BlindAB.minimum ? "Heard" : "Listen"),
                      systemImage: active ? "waveform" : (seconds >= BlindAB.minimum ? "checkmark" : "play.fill"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(active ? tint : .white)
            }
            .frame(maxWidth: .infinity)
            #if os(iOS)
            .padding(.vertical, 50)
            #else
            .padding(.vertical, 29)
            #endif
            .background(LinearGradient(colors: [active ? tint.opacity(0.24) : .white.opacity(0.11),
                                                active ? tint.opacity(0.07) : .white.opacity(0.035)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(active ? tint.opacity(0.85) : .white.opacity(0.18)))
            .shadow(color: active ? tint.opacity(0.20) : .clear, radius: 16)
        }.accessibilityAddTraits(active ? .isSelected : []).accessibilityValue(seconds >= BlindAB.minimum ? "Ready" : "Listen longer")
    }

    private func voteButton(_ title: String, _ choice: BlindAB.Side?) -> some View {
        Button { vote(choice) } label: {
            Text(title).font(.subheadline.bold()).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(choice == nil ? .white : tint)
                .background(choice == nil ? Color.white.opacity(0.08) : tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
        }.disabled(choice != nil && session?.equivalent == true)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(.black).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 50).background(tint, in: Capsule())
        }.keyboardShortcut(.defaultAction)
    }

    private func result(_ game: BlindAB) -> some View {
        VStack(spacing: 10) {
            Text(game.passed ? "You preferred this tuning" : "Keep your current sound").font(.title2.bold())
            Text(game.passed ? "Verification passed  ·  Chosen \(game.confidence) of 3 times on both sides" : "Verification inconclusive")
                .foregroundStyle(tint)
            if game.passed {

                HStack {
                    Text("┄  Current").foregroundStyle(.secondary)
                    Text("━  New EQ").foregroundStyle(tint)
                }.font(.caption.bold())
                Canvas { context, size in
                    var grid = Path()
                    grid.move(to: CGPoint(x: 0, y: size.height/2))
                    grid.addLine(to: CGPoint(x: size.width, y: size.height/2))
                    for hz in [100.0, 1000, 10000] {
                        let x = log(hz/20) / log(min(1000, source.rate * 0.024)) * size.width
                        grid.move(to: CGPoint(x: x, y: 0))
                        grid.addLine(to: CGPoint(x: x, y: size.height))
                        let label = hz == 100 ? "100 Hz" : hz == 1000 ? "1 kHz" : "10 kHz"
                        context.draw(Text(label).font(.caption2).foregroundStyle(.secondary),
                                     at: CGPoint(x: x, y: size.height), anchor: .bottom)
                    }
                    context.stroke(grid, with: .color(.white.opacity(0.13)), lineWidth: 1)
                    for tone in [game.base, game.result] {
                        var path = Path()
                        let g = tone.reference.gains(tone.bass, tone.presence, tone.air)
                        let trim = pa_trim_db(source.rate, g.number, g.bass, g.presence, g.air)
                        for i in 0...128 {
                            let x = Double(i)/128
                            let db = pa_response(source.rate, g.number, g.bass, g.presence, g.air,
                                                 20 * pow(min(1000, source.rate * 0.024), x)) - trim
                            let point = CGPoint(x: x * size.width, y: (0.5 - min(7, max(-7, db))/16) * size.height)
                            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                        context.stroke(path, with: .color(tone == game.base ? .gray : tint),
                                       style: StrokeStyle(lineWidth: 2, dash: tone == game.base ? [5,4] : []))
                    }
                }.frame(height: 82).clipped().accessibilityLabel("Current and new EQ. Changes listed below.")
                ForEach(BlindAB.Axis.allCases, id: \.self) { axis in
                    let delta = game.result[keyPath: axis.path] - game.base[keyPath: axis.path]
                    if delta != 0 {
                        HStack {
                            Text(axis.rawValue.capitalized)
                            Spacer()
                            Text(axis.range.upperBound == 6 ? String(format: "%+.2f dB", delta) :
                                    String(format: "%+.1f%%", delta * 100)).monospacedDigit()
                        }
                    }
                }
                if saveFailed {
                    Text("Save failed. Close to review the current tuning and retry.").foregroundStyle(.orange)
                } else if stale {
                    Text("Track, output or tuning changed. Save unavailable.").font(.footnote).foregroundStyle(.orange)
                } else if source.library { Text("Saves this track’s tuning to Library.").font(.footnote) }
                primary(saving ? "Saving…" : "Apply & Save for " + game.base.reference.fullName) {
                    guard !saving else { return }
                    guard source.valid(), !stale else { stale = true; return }
                    source.preview(nil)
                    saving = true
                    Task { @MainActor in
                        if await source.save(game.result) { dismiss() }
                        else { saveFailed = true; stale = true }
                        saving = false
                    }
                }.disabled(stale || saving).opacity(stale ? 0.5 : 1)
            } else {
                Text(game.explanation).multilineTextAlignment(.center)
                primary("Done") { dismiss() }
            }
        }
    }

    private func stop() {
        interrupted = true
        source.preview(nil)
    }

    private func play(_ value: BlindAB.Side, configure: Bool = false) {
        guard source.valid(), let pair = session?.pair else { stop(); return }
        guard let current = source.playback() else { paused = true; return }
        let changedSource = generation != current
        guard configure || changedSource || value != side else { return }
        if changedSource { session?.resetListening() }
        generation = current
        side = value
        let preview = BlindPreview(pair: pair, side: side, configure: configure || changedSource)
        request = preview.request
        credited = 0
        quiet = false
        lastSound = ProcessInfo.processInfo.systemUptime
        source.preview(preview)
    }

    private func vote(_ choice: BlindAB.Side?) {
        guard source.valid() else { stop(); return }
        guard let current = source.playback(), current == generation else { return }
        let progress = source.progress()
        if UInt32(progress >> 32) == request && UInt32(truncatingIfNeeded: progress) == 1 {
            session?.markEquivalent()
        }
        guard session?.vote(choice) == true else { return }
        if session?.finished == true { source.preview(nil) } else { play(session?.first ?? .a, configure: true) }
    }

    private func tick() {
        guard !interrupted, !saving, !confirming else { return }
        #if os(iOS)
        guard phase != .background else { return }
        #endif
        if session?.finished == true {
            if !source.valid() && !stale { stale = true }
            return
        }
        guard source.valid() else { stop(); return }
        guard let current = source.playback() else {
            if !paused { source.preview(nil); paused = true }
            return
        }
        let resumed = paused
        if paused { paused = false }
        guard session?.pair != nil else { return }
        if resumed || generation != current { play(side, configure: true); return }
        let now = ProcessInfo.processInfo.systemUptime
        let progress = source.progress()
        // Reserve the first quarter second for the queued file buffers and fade.
        guard UInt32(progress >> 32) == request else { return }
        let frames = UInt32(truncatingIfNeeded: progress)
        if frames == 1 {
            session?.markEquivalent()
            return
        }
        let heard = Double(frames) / source.rate - 0.25
        if heard > credited {
            session?.listen(side, seconds: heard - credited)
            credited = heard
            lastSound = now
        }
        quiet = now - lastSound > 0.65
    }
}

private extension View {
    @ViewBuilder func shortcut(_ key: KeyEquivalent) -> some View {
        #if os(macOS)
        keyboardShortcut(key, modifiers: [])
        #else
        self
        #endif
    }
}
