import AVFoundation
import MediaPlayer
import SwiftUI

private final class Discovery: NSObject, ObservableObject, NetServiceBrowserDelegate,
  NetServiceDelegate
{
  private let browser = NetServiceBrowser()
  private var services: [NetService] = []
  @Published var hosts: [String] = []
  @Published var message = ""
  private var search: Task<Void, Never>?
  private static let port = 47831
  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    message = "Check Local Network access in Settings."
    search?.cancel()
  }
  func find() {
    search?.cancel()
    browser.stop()
    message = "Looking for Macs…"
    search = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(6))
      guard !Task.isCancelled, let self else { return }
      self.browser.stop()
      if self.hosts.isEmpty { self.message = "No Mac found. Check Wi-Fi and Allow LAN on Mac." }
    }
    hosts = []
    services = []
    browser.delegate = self
    browser.searchForServices(ofType: "_aeq._tcp.", inDomain: "local.")
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool
  ) {
    services.append(service)
    service.delegate = self
    service.resolve(withTimeout: 5)
  }
  func netServiceDidResolveAddress(_ sender: NetService) {
    guard let host = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
      host.hasSuffix(".local"), sender.port == Self.port
    else { return }
    message = ""
    let next = "http://" + host + ":\(Self.port)"
    if !hosts.contains(next) { hosts.append(next) }
  }
}

/// Shared tint token also referenced by Core/OwnedLibrary.swift (untouched).
let ice = B2.champagne

enum PlayerType {
  static let heading = Font.title2.weight(.semibold)
  static let name = Font.headline.weight(.semibold)
  static let control = Font.subheadline.weight(.semibold)
  static let band = Font.footnote.weight(.medium)
}

var backdrop: some View {
  B2AmbientBackdrop(seed: "Midnight Horizon", intensity: 0.96, enhanced: true)
}

struct SignalEmblem: View {
  var disconnected = false
  var body: some View {
    Canvas { context, size in
      let mid = CGPoint(x: size.width / 2, y: size.height / 2)
      let steps = 32
      let samples = 160
      for line in 0...steps {
        let phase = Double(line) / Double(steps)
        var wave = Path()
        for step in 0...samples {
          let t = Double(step) / Double(samples)
          let envelope = pow(sin(.pi * t), 2)
          let carrier = sin(t * 14 + phase * 4) + 0.40 * cos(t * 24 - phase * 3)
          let amplitude = disconnected ? 0.65 : 1.0
          let y = mid.y + amplitude * envelope * (carrier * 42 + (phase - 0.5) * 52)
          let point = CGPoint(x: size.width * t, y: y)
          if disconnected && (70...90).contains(step) { continue }
          if step == 0 || (disconnected && step == 91) { wave.move(to: point) } else { wave.addLine(to: point) }
        }
        let accent = line.isMultiple(of: steps / 3)
        let ink = GraphicsContext.Shading.linearGradient(
          Gradient(colors: [.clear, B2.champagneDeep, B2.ivory, B2.champagne, .clear]),
          startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        context.drawLayer { layer in
          layer.opacity = accent ? 0.92 : 0.24
          layer.stroke(wave, with: ink, lineWidth: accent ? 1.4 : 0.65)
          if accent {
            layer.addFilter(.blur(radius: 6))
            layer.stroke(wave, with: ink, lineWidth: 3.2)
          }
        }
      }
    }
    .frame(width: nil, height: disconnected ? 146 : 196)
    .overlay {
      if disconnected {
        Image(systemName: "bolt.slash.fill").foregroundStyle(B2.caution).font(.title2)
      }
    }
    .accessibilityHidden(true)
  }
}

extension View {
  func glass() -> some View {
    frame(maxWidth: .infinity)
      .padding(20)
      .b2GlassCard(cornerRadius: 26, tintOpacity: 0.40)
  }
}

struct Mobile: View {
  @Environment(\.scenePhase) private var libraryPhase
  @StateObject private var receiver = Receiver()
  @StateObject private var activity = ActivityController()
  @AppStorage("AEQ.showActivity") private var showActivity = true
  @State private var route = PhoneRoute.current()
  @StateObject private var owned: OwnedPlayer = {
    #if DEBUG && targetEnvironment(simulator)
    if CommandLine.arguments.contains("--qa-owned") || CommandLine.arguments.contains("--qa-b2") {
      return .previewLibrary()
    }
    #endif
    return OwnedPlayer()
  }()
  enum Tab { case library, stream }
  @State private var tab = Tab.library
  @State private var pendingPair: Pair?
  @State private var candidate: Pair?
  @State private var pairing = false
  @StateObject private var session = LibrarySession()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var rootSpring: Animation {
    reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.40, dampingFraction: 0.88)
  }

  /// Concept-B-inspired Floating Elevated Liquid Glass Mini-Player capsule
  /// using the same unified native Liquid Glass as the system tab bar.
  @ViewBuilder private var nowPlayingStrip: some View {
    if receiver.wanted && tab == .library {
      let isOn = receiver.displayState?.bypass != true
      HStack(spacing: 10) {
        Button {
          withAnimation(rootSpring) { tab = .stream }
        } label: {
          HStack(spacing: 12) {
            B2ProceduralArt(seed: receiver.song?.title ?? "Midnight Horizon", side: 44)
            VStack(alignment: .leading, spacing: 2) {
              Text(receiver.song?.title ?? "Mac audio")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
              HStack(spacing: 6) {
                Circle()
                  .fill(isOn ? B2.champagne : Color.white.opacity(0.32))
                  .frame(width: 6, height: 6)
                  .shadow(color: isOn ? B2.champagne.opacity(0.85) : .clear, radius: 4)
                Text("Stream · " + receiver.message)
                  .font(.caption)
                  .foregroundStyle(B2.muted)
              }
            }
            .lineLimit(1)
            Spacer(minLength: 4)
          }
          .contentShape(Rectangle())
        }
        Button { receiver.pause() } label: {
          Image(systemName: "pause.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .b2GlassCircle(size: 38)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Pause Stream")
      }
      .buttonStyle(.plain)
      .padding(.leading, 10)
      .padding(.trailing, 8)
      .padding(.vertical, 8)
      .b2FloatingDock(cornerRadius: 24, warm: isOn)
      .shadow(color: .black.opacity(0.42), radius: 18, y: 8)
      .padding(.horizontal, 14)
      .padding(.bottom, 8)
    } else if let song = owned.selection, tab == .stream || !session.showingPlayer {
      let isOn = !session.original
      HStack(spacing: 6) {
        Button {
          withAnimation(rootSpring) {
            tab = .library
            session.showingPlayer = true
          }
        } label: {
          HStack(spacing: 12) {
            LibraryArt(player: owned, song: song, side: 44, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
              Text(song.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
              HStack(spacing: 6) {
                Circle()
                  .fill(isOn ? B2.champagne : Color.white.opacity(0.28))
                  .frame(width: 6, height: 6)
                  .shadow(color: isOn ? B2.champagne.opacity(0.85) : .clear, radius: 4)
                Text(tab == .stream ? "Library · " + song.artist : song.artist)
                  .font(.caption)
                  .foregroundStyle(B2.muted)
                  .lineLimit(1)
              }
            }
            Spacer(minLength: 4)
          }
          .contentShape(Rectangle())
        }
        .accessibilityLabel("\(song.title), \(song.artist)")
        .accessibilityValue(isOn ? "AEQ On" : "AEQ Off")

        Button { session.toggle(owned) } label: {
          Image(systemName: owned.playback.isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: 15, weight: .semibold))
            .offset(x: owned.playback.isPlaying ? 0 : 1)
            .foregroundStyle(.white)
            .b2GlassCircle(size: 38, active: owned.playback.isPlaying)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(owned.playback.isPlaying ? "Pause Library" : "Play Library")
        .disabled(!owned.playback.isPlaying && (owned.busy || !owned.playback.loaded || owned.pendingProfile != nil))

        Button { session.skip(owned, back: false) } label: {
          Image(systemName: "forward.end.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white.opacity(0.90))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Next track")
        .disabled(owned.busy || session.transitioning || owned.pendingProfile != nil || session.queue.next() == nil)
      }
      .buttonStyle(.plain)
      .padding(.leading, 10)
      .padding(.trailing, 8)
      .padding(.vertical, 8)
      .b2FloatingDock(cornerRadius: 24, warm: isOn)
      .shadow(color: .black.opacity(0.42), radius: 18, y: 8)
      .padding(.horizontal, 14)
      .padding(.bottom, 8)
    }
  }

  private var rootBackdrop: some View {
    let v = owned.values
    let eqEnergy = abs(v.bass) + abs(v.presence) + abs(v.air) + v.space * 3.0 + v.boost * 3.0
    let isStream = tab == .stream
    return B2AmbientBackdrop(
      cover: isStream ? nil : owned.cover,
      seed: isStream ? (receiver.song?.title ?? "Midnight Horizon") : (owned.selection?.title ?? "Midnight Horizon"),
      intensity: (isStream || session.showingPlayer) ? 1.0 : 0.90,
      enhanced: isStream ? (receiver.displayState?.bypass != true) : !session.original,
      eqEnergy: isStream ? 0 : eqEnergy
    )
  }

  var body: some View {
    ZStack {
      rootBackdrop

      if tab == .library {
        PocketLibrary(
          player: owned,
          session: session,
          route: route,
          streamActive: receiver.wanted,
          openStream: { withAnimation(rootSpring) { tab = .stream } },
          miniPlayer: AnyView(nowPlayingStrip)
        )
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
      } else {
        Dashboard(
          receiver: receiver,
          pairing: $pairing,
          libraryPlaying: owned.playback.isPlaying,
          showBottomScrim: owned.selection != nil,
          openLibrary: { withAnimation(rootSpring) { tab = .library } }
        )
        .safeAreaInset(edge: .bottom, spacing: 0) { nowPlayingStrip }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
      }
    }
    .animation(rootSpring, value: tab)
    .tint(B2.champagne)
    .environmentObject(activity)
    .onAppear {
      #if DEBUG && targetEnvironment(simulator)
      let args = CommandLine.arguments
      if args.contains("--qa-b2") {
        session.observe(owned)
        owned.installSilentTransport()
        session.seedB2Demo(owned, downloadedCount: args.contains("empty") ? 0 : 4)
        if owned.songs.count >= 6 {
          session.edit(owned) { queue in
            // Queue the last two tracks so Next in Queue never duplicates top Playing Next rows.
            queue.enqueue(owned.songs[4].id, first: false)
            queue.enqueue(owned.songs[5].id, first: false)
            queue.loop = .all
          }
        }
        if args.contains("off") {
          session.compare(owned)
        }
        if args.contains("player") || args.contains("eq") || args.contains("queue") {
          session.showingPlayer = true
        } else if args.contains("library") || args.contains("tracks") || args.contains("artists") || args.contains("playlists") || args.contains("playlist-detail") || args.contains("add-playlist") || args.contains("settings") || args.contains("offline") || args.contains("empty") {
          session.showingPlayer = false
        } else if args.contains("stream") {
          session.showingPlayer = false
          tab = .stream
          if !args.contains("unpaired") {
            receiver.pair = Pair("https://studio.example.invalid", key: String(repeating: "0", count: 64))
            receiver.state = RemoteState(
              revision: UUID().uuidString,
              current: .init(preset: "sony", bass: 2.75, presence: -1.25, air: 2.0,
                             width: 1.12, crossfeed: 0.1, space: 0.24, boost: 0.15),
              active: true, bypass: args.contains("off"), muted: true
            )
            receiver.demoSong()
            receiver.message = "Live"
            receiver.wanted = true
            receiver.queued = 0.75
            receiver.latency = 42
            receiver.meter.update(bands: [0.74, 0.86, 0.66, 0.54], rms: 0.70, peak: 0.40)
            owned.playback.isPlaying = false
          }
        }
        if args.contains("verify") {
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            // 1. Toggle On switch (bypass Off <-> On)
            precondition(!session.original)
            session.compare(owned)
            precondition(session.original)
            session.compare(owned)
            precondition(!session.original)
            // 2. Profile switch + EQ edits + draft restore + two-tier scope switch
            owned.switchEQScope(.songOverride)
            owned.values.bass = 3.5
            session.tune(owned)
            precondition(owned.dirty)
            session.keepDraft(owned)
            owned.change(.clarity)
            precondition(owned.profile == .clarity)
            owned.change(.sony)
            precondition(session.canRestore(owned))
            session.restoreDraft(owned)
            precondition(owned.values.bass == 3.5)
            // Verify Headphone Default scope saves & resolves across tracks
            owned.switchEQScope(.headphoneDefault)
            owned.values.space = 0.42
            owned.values.crossfeed = 0.18
            owned.values.boost = 0.22
            owned.saveHeadphoneDefault()
            precondition(owned.headphoneDefaults[.sony]?.space == 0.42 && owned.headphoneDefaults[.sony]?.crossfeed == 0.18 && owned.headphoneDefaults[.sony]?.boost == 0.22)
            // Verify optimistic scrubber seek lock holds target against stale ticks
            let seekInfo = owned.prepareSeek(125.0)
            precondition(owned.playback.position == 125.0)
            var stale = owned.playback
            stale.seekID = 0
            stale.position = 84.0
            owned.receivePlayback(stale)
            precondition(owned.playback.position == 125.0)
            stale.seekID = seekInfo.id
            stale.position = 125.5
            owned.receivePlayback(stale)
            precondition(owned.playback.position == 125.5)
            // 3. Offline downloads + Queue manipulation
            precondition(session.downloads.count == 4)
            precondition(session.queue.manual.count == 2)
            let savedManual = session.queue.manual
            session.edit(owned) { $0.manual.removeAll() }
            precondition(session.queue.manual.isEmpty)
            session.edit(owned) { $0.manual.insert(contentsOf: savedManual, at: 0) }
            precondition(session.queue.manual.count == 2)
            // 4. Offline context vs Library context isolation
            if let firstDownloaded = owned.songs.first(where: { session.downloads[$0.id] != nil }) {
              session.choose(firstDownloaded, player: owned, play: false, context: .offline)
              precondition(session.queue.context == .offline && session.queue.order.count == 4)
              session.choose(firstDownloaded, player: owned, play: false, context: .all)
              precondition(session.queue.context == .all && session.queue.order.count == owned.songs.count)
            }
            // 5. Stream reset semantics (Factory keeps preset, Flat resets to .flat) + Audit §2 re-selecting current preset force-resyncs
            let sonyEdited = RemoteState.Tuning(preset: "sony", bass: 2.5, presence: -1.0, air: 1.5, width: 1.1, crossfeed: 0.1, space: 0.2, boost: 0.1)
            var sonyFactory = RemoteState.Tuning.flat
            sonyFactory.preset = sonyEdited.preset
            precondition(sonyFactory.preset == "sony" && sonyFactory.bass == 0 && sonyFactory != .flat)
            precondition(RemoteState.Tuning.flat.preset == "flat" && RemoteState.Tuning.flat.bass == 0)
            receiver.libraryPlayer = owned
            receiver.pair = Pair("https://studio.example.invalid", key: String(repeating: "0", count: 64))
            receiver.state = RemoteState(
              revision: UUID().uuidString,
              current: RemoteState.Tuning(preset: "sony", bass: 0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.60, boost: 0.80),
              active: true, bypass: false, muted: false
            )
            // owned already has Sony headphone default saved above (space=0.42, crossfeed=0.18, boost=0.22);
            // re-selecting .sony while already on .sony & !bypass MUST force-resync instead of returning nil!
            let resyncTask = receiver.selectProfile(.sony)
            precondition(resyncTask != nil, "Re-selecting current preset during Stream must force-resync with Mac")
            precondition(receiver.pending?.current.space == 0.42 && receiver.pending?.current.boost == 0.22,
                         "Stream preset re-selection must send canonical Sony default parameters")
            resyncTask?.cancel()
            receiver.pending = nil
            receiver.pair = nil
            receiver.state = nil
            // 6. Shuffle & Repeat cycling
            let wasShuffled = session.queue.shuffled
            session.edit(owned) { $0.toggleShuffle() }
            precondition(session.queue.shuffled != wasShuffled)
            let initialLoop = session.queue.loop
            session.edit(owned) { $0.loop = $0.loop.next }
            precondition(session.queue.loop != initialLoop)
            session.edit(owned) { $0.loop = initialLoop }
            precondition(session.queue.loop == initialLoop)
            // 7. Artist navigation & deduplicated Artist context resolution
            if let playing = owned.selection {
              let primary = AlbumGrouping.primaryArtist(for: playing)
              let ctx = ListeningQueue.Context.artist(primary)
              precondition(!primary.isEmpty && ctx.contains(playing))
            }
            // 8. Synced Playlists CRUD, reorder, and playlist queue context
            precondition(session.playlists.count == 4)
            let created = await session.createPlaylist(name: "QA Evening Mix", trackIds: [owned.songs[0].id, owned.songs[1].id], player: owned)
            precondition(created != nil && created?.trackIds.count == 2)
            let pid = created!.id
            let appended = await session.addTracks([owned.songs[2].id], to: pid, player: owned)
            precondition(appended?.trackIds == [owned.songs[0].id, owned.songs[1].id, owned.songs[2].id])
            let reordered = await session.reorderPlaylist(id: pid, trackIds: [owned.songs[2].id, owned.songs[0].id, owned.songs[1].id], player: owned)
            precondition(reordered?.trackIds.first == owned.songs[2].id)
            let renamed = await session.renamePlaylist(id: pid, name: "QA Midnight Mix", player: owned)
            precondition(renamed?.name == "QA Midnight Mix")
            if let activePlaylist = renamed {
              // Index 1 is owned.songs[0], which is already loaded on the silent QA transport.
              session.playPlaylist(activePlaylist, startingAt: 1, player: owned, shuffle: false)
              if case .playlist(let activeId, let activeName) = session.queue.context {
                precondition(activeId == pid && activeName == "QA Midnight Mix")
                precondition(session.queue.order == [owned.songs[2].id, owned.songs[0].id, owned.songs[1].id])
              } else { preconditionFailure("Expected playlist queue context") }
            }
            let removed = await session.removeTrack(at: 1, from: pid, player: owned)
            precondition(removed?.trackIds.count == 2)
            let deleted = await session.deletePlaylist(id: pid, player: owned)
            precondition(deleted && session.playlist(id: pid) == nil && session.playlists.count == 4)
            let proof = FileManager.default.temporaryDirectory.appendingPathComponent("aeq-b2-verify")
            try? "PASS B2 iOS model states verified: On/Off bypass, profile switch/draft restore, offline vs library context, stream reset semantics, queue edit/undo, shuffle, repeat, artist navigation and playlists CRUD/playback".write(to: proof, atomically: true, encoding: .utf8)
          }
        }
        return
      }
      if args.contains("--queue-demo") {
        session.observe(owned)
        session.edit(owned) { queue in
          queue.enqueue("1", first: false)
          queue.enqueue("2", first: false)
          if !args.contains("queue") { queue.loop = .all }
        }
        return
      }
      #endif
      let routeRef = route.load().reference
      let initialRef = routeRef != .flat ? routeRef : owned.profile
      owned.syncOutput(route.identity, active: owned.selection == nil ? initialRef : owned.profile)
      session.observe(owned)
      session.start(owned)
      activity.librarySession = session
      receiver.librarySession = session
      activity.installCommands(receiver, owned)
      activity.refresh()
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { event in
      let next = PhoneRoute.current()
      let unplugged = (event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
        == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
      if next.identity != route.identity || unplugged {
        session.routeChanged(owned)
        if next.identity != route.identity { owned.syncOutput(next.identity, active: next.load().reference) }
        else { owned.routeChanged() }
        session.endComparison(owned)
        session.tune(owned)
      }
      route = next
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { _ in
      session.cancelStart()
      session.pause(owned)
    }
    .onChange(of: owned.selection?.id) { _, id in
      if id == nil { session.showingPlayer = false; session.cancelStart() }
    }
    .task {
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(3)) } catch { break }
        session.poll(owned)
      }
    }
    .onChange(of: libraryPhase) { _, phase in
      if phase == .active { owned.restore() } else { session.checkpoint(owned) }
    }
    .onChange(of: showActivity) { _, _ in activity.refresh() }
    .onChange(of: tab) { _, value in
      if value == .library { owned.restore(onEntry: true) }
      else if !receiver.wanted {
        if receiver.pair == nil { receiver.pair = Pair.load() }
        receiver.refresh()
      }
    }
    #if DEBUG && targetEnvironment(simulator)
    .onAppear {
      let args = CommandLine.arguments
      if args.contains("--qa-b2") { return }
      if args.contains("--parity-player") || args.contains("--parity-eq") { session.showingPlayer = true }
      if args.contains("--qa-switch") && !args.contains("--qa-catalog") {
        _ = Task { @MainActor in
          try await Task.sleep(for: .milliseconds(500))
          precondition(tab == .library && owned.playback.isPlaying)
          owned.installSilentTransport()
          let intent = owned.pauseCount
          tab = .stream
          try await Task.sleep(for: .milliseconds(650))
          precondition(owned.pauseCount == intent && owned.playback.isPlaying)
          receiver.pair = Pair("https://studio.example.invalid", key: String(repeating: "0", count: 64))
          receiver.play()
          precondition(receiver.wanted && owned.pauseCount > intent)
          tab = .library
          try await Task.sleep(for: .milliseconds(650))
          precondition(receiver.wanted && receiver.ownsPlayback && receiver.message == "Live" && !owned.playback.isPlaying)
          activity.setPlaying(false)
          precondition(!receiver.wanted)
          activity.setPlaying(true)
          precondition(receiver.wanted)
          owned.toggle()
          try await Task.sleep(for: .milliseconds(150))
          precondition(!receiver.wanted && !receiver.ownsPlayback && owned.playback.isPlaying)
          tab = .stream
          try await Task.sleep(for: .milliseconds(350))
          activity.setPlaying(false)
          try await Task.sleep(for: .milliseconds(150))
          precondition(!owned.playback.isPlaying && !receiver.wanted)
          activity.setPlaying(true)
          try await Task.sleep(for: .milliseconds(150))
          precondition(owned.playback.isPlaying && !receiver.wanted)
          NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
          try await Task.sleep(for: .milliseconds(150))
          precondition(!owned.playback.isPlaying)
          activity.setPlaying(true)
          try await Task.sleep(for: .milliseconds(150))
          precondition(owned.playback.isPlaying)
          NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
          try await Task.sleep(for: .milliseconds(150))
          precondition(!owned.playback.isPlaying)
          owned.close()
          receiver.play()
          try await Task.sleep(for: .milliseconds(150))
          precondition(receiver.wanted && receiver.message == "Live")
          let proof = FileManager.default.temporaryDirectory.appendingPathComponent("aeq-switch")
          try "PASS Library and Stream survive tab changes, explicit handoff both ways, remote controls, interruption, unplug and close".write(to: proof, atomically: true, encoding: .utf8)
        }
      }
      if !args.contains("--qa-catalog") && (args.contains("--qa-control") || args.contains("--qa-live") || args.contains("--qa-pair")) { tab = .stream }
      if args.contains("--qa-control") {
        Task {
          let pair = await Task.detached { () -> Pair? in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("aeq-qa-pipe")
            guard let input = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? input.close() }
            guard let data = try? input.readToEnd() else { return nil }
            return try? JSONDecoder().decode(Pair.self, from: data)
          }.value
          if let pair, pair.url.host == "127.0.0.1" {
            if args.contains("--qa-safety") {
              await receiver.checkSafety(pair)
            } else {
              receiver.connect(pair)
              if args.contains("--qa-island") {
                if args.contains("--qa-song") { receiver.demoSong() }
                receiver.play()
              }
            }
          }
        }
      }
      if args.contains("--qa-pair") { pairing = true }
      if args.contains("--qa-live") {
        receiver.pair = Pair("https://studio.example.invalid", key: String(repeating: "0", count: 64))
        receiver.state = RemoteState(
          revision: "demo",
          current: .init(
            preset: "clarity", bass: 1.5, presence: 0, air: 0.5, width: 1.1, crossfeed: 0.1,
            space: 0.24, boost: 0), active: true, bypass: false, muted: true)
        if args.contains("--qa-song") { receiver.demoSong() }
        receiver.message = "Live"
        if args.contains("playing") { receiver.message = "Ready" }
        else {
          receiver.play()
          if args.contains("--browse-library") { tab = .library }
        }
        receiver.queued = 0.75
        receiver.latency = 96
      }
    }
    #endif
    .onOpenURL { url in
      guard let next = Pair(url.absoluteString, key: "") else {
        receiver.pairingError = "Invalid pairing link"
        pairing = true
        return
      }
      if pairing {
        pendingPair = next
        pairing = false
      } else {
        candidate = next
      }
    }
    .alert(
      "Pair with this Mac?",
      isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }),
      presenting: candidate
    ) { next in
      Button("Pair") {
        tab = .stream
        pairing = false
        receiver.connect(next)
      }
      Button("Cancel", role: .cancel) {}
    } message: { next in
      Text(
        next.url.absoluteString
          + (next.url.scheme == "http" ? "\nUnencrypted · only use on trusted Wi-Fi." : ""))
    }
    .sheet(
      isPresented: $pairing,
      onDismiss: {
        if let pendingPair {
          candidate = pendingPair
          self.pendingPair = nil
        }
      }
    ) { PairSheet(receiver: receiver) }
  }
}

// MARK: - Pairing Sheet

private struct PairSheet: View {
  @ObservedObject var receiver: Receiver
  @StateObject private var discovery = Discovery()
  @Environment(\.dismiss) var dismiss
  @State private var address = ""
  @State private var key = ""
  @State private var manual = false
  @State private var scanned: Pair?
  @State private var showMethods = false
  init(receiver: Receiver) {
    self.receiver = receiver
    #if DEBUG && targetEnvironment(simulator)
      if CommandLine.arguments.contains("--qa-pair") {
        let mock =
          "aeq://pair?url=https://studio.example.invalid&token=" + String(repeating: "0", count: 64)
        _address = State(initialValue: mock)
        _showMethods = State(initialValue: true)
      }
    #endif
  }
  @ViewBuilder private func confirm(_ pair: Pair?) -> some View {
    Button {
      if let pair {
        receiver.connect(pair)
        if receiver.pair == pair { dismiss() }
      }
    } label: {
      Text("Pair Mac").font(PlayerType.control).frame(maxWidth: .infinity, minHeight: 50)
        .background(pair == nil ? Color.white.opacity(0.12) : B2.champagne, in: Capsule())
        .foregroundStyle(pair == nil ? Color.white.opacity(0.82) : B2.ink)
        .contentShape(Capsule())
    }.buttonStyle(.plain)
      .disabled(pair == nil)
    Label("This iPhone stores the token in Keychain.", systemImage: "lock.shield")
      .font(.footnote).foregroundStyle(.white.opacity(0.76))
    if !receiver.pairingError.isEmpty {
      Text(receiver.pairingError).foregroundStyle(B2.caution)
    }
  }

  private func review(_ pair: Pair) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      Label("Pair with this Mac?", systemImage: "macbook.and.iphone")
        .font(PlayerType.name).foregroundStyle(B2.champagne)
      Text(pair.url.absoluteString).font(.body.monospaced())
        .fixedSize(horizontal: false, vertical: true)
      Text("Check this address against the one in AEQ Stream on your Mac.")
        .foregroundStyle(B2.muted)
      if pair.url.scheme == "http" {
        Text("Unencrypted. Use only on trusted Wi-Fi.").foregroundStyle(B2.caution)
      }
      confirm(pair)
      Divider()
      Button {
        scanned = nil
        receiver.pairingError = ""
      } label: {
        Label("Use another code", systemImage: "qrcode.viewfinder")
          .frame(minHeight: 44).contentShape(Rectangle())
      }.buttonStyle(.plain).foregroundStyle(B2.champagne)
    }.glass()
  }

  var body: some View {
    let pair = Pair(address, key: key)
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text("Pair Mac").font(PlayerType.heading)
          Spacer()
          Button {
            dismiss()
          } label: {
            Text("Cancel").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }
        }
        if let scanned {
          review(scanned)
        } else {
          VStack(alignment: .leading, spacing: 6) {
            PairCamera { link in
              scanned = Pair(link, key: "")
              showMethods = scanned == nil
              manual = false
              address = ""
              key = ""
              receiver.pairingError = ""
            }
            Divider()
            Button {
              discovery.find()
            } label: {
              HStack {
                Label("Find nearby Macs", systemImage: "wifi")
                Spacer()
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
              }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(B2.champagne)
            if !discovery.message.isEmpty {
              Text(discovery.message).font(.footnote).foregroundStyle(B2.champagne)
            }
            ForEach(discovery.hosts, id: \.self) { host in
              Button {
                manual = true
                showMethods = true
                key = ""
                address = host
              } label: {
                Text(host).frame(minHeight: 44)
              }
            }
          }.glass()
          VStack(alignment: .leading, spacing: 10) {
            Button {
              showMethods.toggle()
            } label: {
              HStack {
                Label("Other ways to pair", systemImage: "link")
                Spacer()
                Image(systemName: showMethods ? "chevron.up" : "chevron.down")
                  .font(.footnote.weight(.medium))
              }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(B2.champagne)
              .accessibilityLabel("Other ways to pair")
              .accessibilityValue(showMethods ? "Expanded" : "Collapsed")
              .accessibilityHint("Paste a private link or enter a URL and token")
            if showMethods {
              Divider()
              if manual {
                Text("Stream address").font(PlayerType.control)
                TextField(
                  "", text: $address, prompt: Text("https://").foregroundColor(.white.opacity(0.65))
                ).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                  .field().accessibilityLabel("Stream address")
                Text("Access token").font(PlayerType.control)
                SecureField(
                  "", text: $key, prompt: Text("Paste token").foregroundColor(.white.opacity(0.65))
                ).field().accessibilityLabel("Access token")
              } else {
                HStack {
                  Text("Private pairing link").font(PlayerType.control)
                  Spacer()
                  if UIPasteboard.general.hasStrings {
                    PasteButton(payloadType: String.self) { items in
                      if let first = items.first { address = first }
                    }.buttonBorderShape(.capsule)
                  } else {
                    Image(systemName: "lock.fill").foregroundStyle(B2.champagne).accessibilityHidden(true)
                  }
                }.frame(minHeight: 44)
                SecureField(
                  "", text: $address,
                  prompt: Text("Paste from AEQ Stream").foregroundColor(.white.opacity(0.65))
                ).field().accessibilityLabel("Private pairing link")
              }
              if let pair {
                Text(pair.url.absoluteString)
                if pair.url.scheme == "http" {
                  Text("Unencrypted. Use only on trusted Wi-Fi.").foregroundStyle(B2.caution)
                }
              } else if !address.isEmpty {
                Text(
                  manual
                    ? "Enter the Mac URL and its 64-character token."
                    : "Use the full aeq://pair link from your Mac."
                ).font(.footnote).foregroundStyle(B2.champagne)
              }
              confirm(pair)
              Divider()
              Button {
                manual.toggle()
                address = ""
                key = ""
                receiver.pairingError = ""
              } label: {
                HStack {
                  Label(manual ? "Pairing link" : "URL & token", systemImage: manual ? "link" : "key")
                  Spacer()
                  Image(systemName: "chevron.right").font(.footnote.weight(.medium))
                }.frame(minHeight: 44).contentShape(Rectangle())
              }.buttonStyle(.plain).foregroundStyle(B2.champagne)
                .accessibilityLabel(manual ? "Pairing link" : "URL & token")
            }
          }.glass()
        }
      }.font(.subheadline).padding(22)
    }
    .background { backdrop }
    .tint(B2.champagne)
    .preferredColorScheme(.dark)
  }
}

extension View {
  fileprivate func field() -> some View {
    padding(.horizontal, 14).frame(minHeight: 48)
      .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
  }
}

// MARK: - Formatting & Luminous Warm-Champagne 3-Node Interactive EQ Curve

func decibels(_ raw: Double) -> String {
  let value = roundedDB(raw)
  let sign = value > 0 ? "+" : value < 0 ? "−" : ""
  return sign + abs(value).formatted(.number.precision(.fractionLength(0...2))) + " dB"
}

/// Interactive ±6 dB user EQ response curve with 3 draggable warm-champagne control nodes
/// plotted along the rendered user EQ curve (Bass @ 60 Hz, Presence @ 2.6 kHz, Air @ 14 kHz),
/// plus a delicate dashed reference line showing the headphone preset's combined curve.
struct EQTrace: View {
  let current: RemoteState.Tuning
  let bypass: Bool
  let rate: Double
  let draft: RemoteState.Tuning?
  var chartHeight: CGFloat = 224
  var activeBand: String? = nil
  var caption = "Response"
  var locked = false
  var onDragBand: ((String, Double, Bool) -> Void)? = nil
  var onCancelDrag: (() -> Void)? = nil

  @GestureState private var dragActive = false
  @State private var draggedBand: String?
  @State private var dragStartY: CGFloat?
  @State private var dragStartValue: Double?

  private let nodeSpecs: [(hz: Double, label: String, key: String)] = [
    (60.0, "Bass", "bass"),
    (2600.0, "Presence", "presence"),
    (14000.0, "Air", "air"),
  ]

  private var spokenCurve: String {
    if bypass { return "AEQ off, bypassed" }
    let tone = draft ?? current
    return "Bass \(decibels(tone.bass)), Presence \(decibels(tone.presence)), Air \(decibels(tone.air))"
  }

  private func bandGain(_ key: String, in tone: RemoteState.Tuning) -> Double {
    switch key {
    case "bass": return tone.bass
    case "presence": return tone.presence
    case "air": return tone.air
    default: return 0
    }
  }

  var body: some View {
    let highlighted = draggedBand ?? activeBand
    let tone = draft ?? current
    let topPad: CGFloat = 24
    let bottomPad: CGFloat = 22
    let leftPad: CGFloat = 34
    let rightPad: CGFloat = 8

    GeometryReader { geo in
      let plotWidth = max(1, geo.size.width - leftPad - rightPad)
      let plotHeight = max(1, geo.size.height - topPad - bottomPad)
      let zero = plotHeight / 2
      let limit = 6.5
      let gainScale = 0.88 / limit
      let stop = min(20000.0, rate * 0.49)
      let span = log(stop / 20.0)
      let userG = Reference.flat.gains(tone.bass, tone.presence, tone.air)
      let userTrim = pa_trim_db(rate, userG.number, userG.bass, userG.presence, userG.air)
      let combinedG = tone.reference.gains(tone.bass, tone.presence, tone.air)
      let combinedTrim = pa_trim_db(rate, combinedG.number, combinedG.bass, combinedG.presence, combinedG.air)

      Canvas { context, size in
        // Header row inside EQ card
        let controls = ["Bass": tone.bass, "Presence": tone.presence, "Air": tone.air]
        let activeText = highlighted.flatMap { name in controls[name].map { name + "  " + decibels($0) } }
        let headerLabel = bypass ? "AEQ Off · Toggle On to hear EQ" : (activeText ?? caption)
        context.draw(
          Text(headerLabel)
            .font(.caption.weight(.semibold))
            .foregroundStyle(bypass ? B2.muted : (activeText != nil ? B2.champagne : .white.opacity(0.88))),
          at: CGPoint(x: leftPad, y: 8),
          anchor: .leading
        )

        if !bypass {
          if let highlighted, let val = controls[highlighted] {
            context.draw(
              Text(decibels(val))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(B2.champagne),
              at: CGPoint(x: size.width - rightPad, y: 8),
              anchor: .trailing
            )
          } else if tone.reference != .flat {
            context.draw(
              Text("┄ Combined · ━ User EQ")
                .font(.caption2.weight(.medium))
                .foregroundStyle(B2.subdued),
              at: CGPoint(x: size.width - rightPad, y: 8),
              anchor: .trailing
            )
          }
        }

        // Calibrated +6 / 0 / -6 dB y-axis labels
        for (db, label) in [(6.0, "+6"), (0.0, "0"), (-6.0, "−6")] {
          let y = topPad + zero * (1 - gainScale * db)
          context.draw(
            Text(label)
              .font(.caption2.weight(.medium).monospacedDigit())
              .foregroundStyle(db == 0 ? B2.muted : B2.subdued),
            at: CGPoint(x: leftPad - 7, y: y),
            anchor: .trailing
          )
        }

        context.translateBy(x: leftPad, y: topPad)

        // Precision frosted plot enclosure
        let plotRect = CGRect(x: 0, y: 0, width: plotWidth, height: plotHeight)
        let box = Path(roundedRect: plotRect, cornerRadius: 12)
        context.fill(box, with: .color(Color.black.opacity(0.24)))
        context.stroke(box, with: .color(.white.opacity(0.10)), lineWidth: 0.75)

        // Horizontal dB grid lines
        var grid = Path()
        for step in [-6.0, -3.0, 3.0, 6.0] {
          let y = zero * (1 - gainScale * step)
          grid.move(to: CGPoint(x: 0, y: y))
          grid.addLine(to: CGPoint(x: plotWidth, y: y))
        }
        // Log-frequency grid lines; spacious non-overlapping labels (20 Hz, 100 Hz, 1 kHz, 10 kHz)
        let freqGrid: [(Double, String?)] = [
          (20, "20 Hz"), (60, nil), (100, "100 Hz"), (250, nil), (500, nil),
          (1000, "1 kHz"), (2600, nil), (5000, nil), (10000, "10 kHz"), (14000, nil),
        ]
        for (f, caption) in freqGrid where f <= stop + 1 {
          let clamped = min(f, stop)
          let x = plotWidth * log(clamped / 20.0) / span
          if f > 20 && f < stop - 50 {
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: plotHeight))
          }
          if let caption {
            let anchor: UnitPoint = f <= 20 ? .leading : (f >= 10000 ? .trailing : .center)
            let drawX = f <= 20 ? 2 : (f >= 10000 ? min(plotWidth - 2, x + 10) : x)
            context.draw(
              Text(caption)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(B2.subdued),
              at: CGPoint(x: drawX, y: plotHeight + 12),
              anchor: anchor
            )
          }
        }
        context.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 0.6)

        // 0 dB center horizon
        var baseline = Path()
        baseline.move(to: CGPoint(x: 0, y: zero))
        baseline.addLine(to: CGPoint(x: plotWidth, y: zero))
        context.stroke(baseline, with: .color(.white.opacity(0.20)), lineWidth: 0.9)

        // Compute exact user EQ response (relative to flat — nodes lie right on this curve!)
        let userResponse = (0...128).map { i -> Double in
          let hz = 20.0 * exp(span * Double(i) / 128.0)
          return pa_response(rate, userG.number, userG.bass, userG.presence, userG.air, hz) - userTrim
        }
        var userCurve = Path()
        for (i, db) in userResponse.enumerated() {
          let clampedDB = min(limit, max(-limit, db))
          let p = CGPoint(x: plotWidth * Double(i) / 128.0, y: zero * (1 - gainScale * clampedDB))
          if i == 0 { userCurve.move(to: p) } else { userCurve.addLine(to: p) }
        }

        // Optional dashed combined headphone + EQ reference curve
        var combinedCurve: Path? = nil
        if tone.reference != .flat {
          var path = Path()
          for i in 0...128 {
            let hz = 20.0 * exp(span * Double(i) / 128.0)
            let db = min(limit, max(-limit, pa_response(rate, combinedG.number, combinedG.bass, combinedG.presence, combinedG.air, hz) - combinedTrim))
            let p = CGPoint(x: plotWidth * Double(i) / 128.0, y: zero * (1 - gainScale * db))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
          }
          combinedCurve = path
        }

        if bypass {
          context.stroke(
            userCurve,
            with: .color(.white.opacity(0.32)),
            style: StrokeStyle(lineWidth: 1.4, dash: [4, 4])
          )
          context.stroke(baseline, with: .color(B2.muted.opacity(0.7)), lineWidth: 1.6)
        } else {
          context.clip(to: box)

          // Delicate dashed combined headphone curve behind user EQ
          if let combinedCurve {
            context.stroke(
              combinedCurve,
              with: .color(.white.opacity(0.28)),
              style: StrokeStyle(lineWidth: 1.2, dash: [4, 4])
            )
          }

          // Rich warm-champagne boost/cut fill anchored cleanly to the 0 dB axis (Concept B feel)
          var zeroFill = userCurve
          zeroFill.addLine(to: CGPoint(x: plotWidth, y: zero))
          zeroFill.addLine(to: CGPoint(x: 0, y: zero))
          zeroFill.closeSubpath()
          context.fill(
            zeroFill,
            with: .linearGradient(
              Gradient(colors: [
                B2.champagne.opacity(0.46),
                B2.champagneDeep.opacity(0.16),
                B2.champagne.opacity(0.42),
              ]),
              startPoint: CGPoint(x: 0, y: 0),
              endPoint: CGPoint(x: 0, y: plotHeight)
            )
          )
          // Subtle ambient champagne under-glow trailing down from the curve
          var floorFill = userCurve
          floorFill.addLine(to: CGPoint(x: plotWidth, y: plotHeight))
          floorFill.addLine(to: CGPoint(x: 0, y: plotHeight))
          floorFill.closeSubpath()
          context.fill(
            floorFill,
            with: .linearGradient(
              Gradient(colors: [
                B2.champagne.opacity(0.24),
                B2.champagneDeep.opacity(0.10),
                Color.clear,
              ]),
              startPoint: CGPoint(x: 0, y: 0),
              endPoint: CGPoint(x: 0, y: plotHeight)
            )
          )

          // Soft outer luminous bloom
          context.drawLayer { glow in
            glow.addFilter(.blur(radius: 7))
            glow.stroke(
              userCurve,
              with: .linearGradient(
                Gradient(colors: [B2.champagneDeep, B2.ivory, B2.champagne]),
                startPoint: .zero,
                endPoint: CGPoint(x: plotWidth, y: 0)
              ),
              lineWidth: 5.5
            )
          }

          // Crisp luminous spline stroke
          context.stroke(
            userCurve,
            with: .linearGradient(
              Gradient(colors: [B2.champagneDeep, B2.ivory, B2.champagne]),
              startPoint: .zero,
              endPoint: CGPoint(x: plotWidth, y: 0)
            ),
            style: StrokeStyle(lineWidth: draft != nil || draggedBand != nil ? 2.9 : 2.3, lineCap: .round, lineJoin: .round)
          )

          // 3 Luminous Control Nodes positioned on the user EQ curve at each band's center
          for spec in nodeSpecs where spec.hz < stop {
            let x = plotWidth * log(spec.hz / 20.0) / span
            let val = bandGain(spec.key, in: tone)
            let curveDB = pa_response(rate, userG.number, userG.bass, userG.presence, userG.air, spec.hz) - userTrim
            let clamped = min(limit, max(-limit, curveDB))
            let y = zero * (1 - gainScale * clamped)
            let isSelected = highlighted == spec.label
            let outerR: CGFloat = isSelected ? 14 : 10.5
            let ringR: CGFloat = isSelected ? 8.0 : 6.0
            let coreR: CGFloat = isSelected ? 4.0 : 3.2

            if isSelected {
              var guide = Path()
              guide.move(to: CGPoint(x: x, y: 0))
              guide.addLine(to: CGPoint(x: x, y: plotHeight))
              context.stroke(guide, with: .color(B2.champagne.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            let halo = Path(ellipseIn: CGRect(x: x - outerR, y: y - outerR, width: outerR * 2, height: outerR * 2))
            context.fill(halo, with: .color(B2.champagne.opacity(isSelected ? 0.44 : 0.26)))
            let ring = Path(ellipseIn: CGRect(x: x - ringR, y: y - ringR, width: ringR * 2, height: ringR * 2))
            context.fill(ring, with: .color(Color(red: 0.14, green: 0.13, blue: 0.16).opacity(0.80)))
            context.stroke(ring, with: .color(B2.ivory.opacity(isSelected ? 1.0 : 0.92)), lineWidth: 1.5)
            let core = Path(ellipseIn: CGRect(x: x - coreR, y: y - coreR, width: coreR * 2, height: coreR * 2))
            context.fill(core, with: .color(B2.ivory))

            // Show band readout pill beside the active node while dragging or fine-tuning
            if isSelected {
              let pillText = "\(spec.label) \(decibels(val))"
              let labelX = min(plotWidth - 52, max(52, x))
              let labelY = y > 34 ? y - 22 : y + 22
              let plate = CGRect(x: labelX - 48, y: labelY - 11, width: 96, height: 22)
              context.fill(Path(roundedRect: plate, cornerRadius: 11), with: .color(Color(red: 0.12, green: 0.12, blue: 0.16).opacity(0.92)))
              context.stroke(Path(roundedRect: plate, cornerRadius: 11), with: .color(B2.champagne.opacity(0.55)), lineWidth: 0.8)
              context.draw(
                Text(pillText).font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(B2.champagne),
                at: CGPoint(x: labelX, y: labelY)
              )
            }
          }
        }
      }
      .gesture(
        DragGesture(minimumDistance: 6)
          .updating($dragActive) { _, state, _ in state = true }
          .onChanged { value in
            guard !bypass, let onDragBand else { return }
            if draggedBand == nil {
              guard !locked else { return }
              let touchX = value.startLocation.x - leftPad
              let touchY = value.startLocation.y - topPad
              let hit = nodeSpecs.compactMap { spec -> (spec: (hz: Double, label: String, key: String), dist: CGFloat)? in
                guard spec.hz < stop else { return nil }
                let x = plotWidth * log(spec.hz / 20.0) / span
                let curveDB = pa_response(rate, userG.number, userG.bass, userG.presence, userG.air, spec.hz) - userTrim
                let clamped = min(limit, max(-limit, curveDB))
                let y = zero * (1 - gainScale * clamped)
                let dist = hypot(touchX - x, touchY - y)
                return dist <= 32 ? (spec, dist) : nil
              }.min { $0.dist < $1.dist }
              guard let chosen = hit?.spec else { return }
              draggedBand = chosen.label
              dragStartY = value.startLocation.y
              dragStartValue = bandGain(chosen.key, in: current)
            }
            guard let label = draggedBand,
                  let spec = nodeSpecs.first(where: { $0.label == label }),
                  let startY = dragStartY,
                  let startVal = dragStartValue else { return }
            let deltaDB = -Double(value.location.y - startY) / Double(zero * gainScale)
            let raw = min(6.0, max(-6.0, startVal + deltaDB))
            let snapped = (raw / 0.25).rounded() * 0.25
            onDragBand(spec.key, snapped == 0 ? 0 : snapped, false)
          }
          .onEnded { value in
            guard !bypass, let onDragBand,
                  let label = draggedBand,
                  let spec = nodeSpecs.first(where: { $0.label == label }),
                  let startY = dragStartY,
                  let startVal = dragStartValue else {
              let hadDrag = draggedBand != nil
              draggedBand = nil
              dragStartY = nil
              dragStartValue = nil
              if hadDrag { onCancelDrag?() }
              return
            }
            let deltaDB = -Double(value.location.y - startY) / Double(zero * gainScale)
            let raw = min(6.0, max(-6.0, startVal + deltaDB))
            let snapped = (raw / 0.25).rounded() * 0.25
            draggedBand = nil
            dragStartY = nil
            dragStartValue = nil
            onDragBand(spec.key, snapped == 0 ? 0 : snapped, true)
          }
      )
      .onChange(of: dragActive) { _, active in
        if !active && draggedBand != nil {
          draggedBand = nil
          dragStartY = nil
          dragStartValue = nil
          onCancelDrag?()
        }
      }
    }
    .frame(height: chartHeight)
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
    .accessibilityLabel("Interactive EQ curve")
    .accessibilityValue(spokenCurve)
    .contentShape(Rectangle())
  }
}

// MARK: - Stream Details Menu

struct StreamDetails: View {
  @ObservedObject var receiver: Receiver

  var qualityPicker: some View {
    Picker("Stream quality", selection: Binding(
      get: { receiver.dataSaver }, set: { receiver.chooseDataSaver($0) }
    )) {
      Text("Lossless · 32-bit float").tag(false)
      Text("Data Saver · AAC 256 kbps").tag(true)
    }
  }

  var body: some View {
    let output = receiver.displayState
    let muted = output?.muted == true && output?.active == true && !receiver.controlsUnavailable
    let quality = receiver.dataSaver ? "Data Saver" : "Lossless"
    let outputStatus = receiver.controlsUnavailable ? "Mac offline" : output?.active != true
      ? "Mac capture off" : muted ? "Mac muted" : "Mac audible"
    return Menu {
      if let output {
        Toggle(isOn: Binding(get: { muted }, set: { receiver.send(.mute($0)) })) {
          Label("Mute Mac", systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2")
        }
        .accessibilityLabel("Mute Mac")
        .disabled(!output.active || receiver.controlsUnavailable || receiver.editing)
      }
      Divider()
      qualityPicker
      if receiver.wanted && receiver.message == "Live" {
        Text("\(receiver.latency) ms · \(receiver.queued, specifier: "%.2f") s buffer")
      } else {
        Text(outputStatus)
      }
      Divider()
      IslandSetting()
    } label: {
      HStack(spacing: 6) {
        Image(systemName: muted && receiver.wanted ? "speaker.slash.fill" : "waveform")
          .font(.footnote.weight(.semibold))
        Text(muted && receiver.wanted ? "Mac Muted" : "Stream")
          .font(.footnote.weight(.semibold))
          .lineLimit(1)
      }
      .foregroundStyle(muted && receiver.wanted ? B2.champagne : .white.opacity(0.92))
      .padding(.horizontal, 14)
      .frame(minHeight: 38)
      .b2GlassCapsule(active: muted && receiver.wanted)
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .menuOrder(.fixed)
    .accessibilityLabel("Stream details")
    .accessibilityValue(quality + ", " + outputStatus)
    .accessibilityHint("Mute the Mac, view buffering details or change stream quality")
  }
}

// MARK: - Stream View (B2 Cinema Stage Liquid Glass — Zero Original/Processed!)

private struct Dashboard: View {
  @ObservedObject var receiver: Receiver
  @Environment(\.dynamicTypeSize) private var size
  @Binding var pairing: Bool
  let libraryPlaying: Bool
  var showBottomScrim = false
  var openLibrary: (() -> Void)? = nil
  @State private var showEQ = false
  @State private var showStreamSettings = false
  @State private var spotifyUnavailable = false
  @State private var draft: RemoteState.Tuning?
  @State private var adjustingBand: String?
  @State private var fineBand: String?
  @State private var remembered: PhoneTone?
  @State private var showMoreControls = false
  @State private var showTrimInfo = false
  @AppStorage("AEQ.showActivity") private var showLiveActivity = true
  @EnvironmentObject private var activity: ActivityController
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var streamPageSpring: Animation {
    reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.34, dampingFraction: 0.88)
  }

  private var live: Bool { receiver.message == "Live" && receiver.wanted }
  private var unavailable: Bool { receiver.controlsUnavailable }
  private var enhanced: Bool { receiver.displayState?.bypass != true }

  private var playbackStatus: String {
    if unavailable {
      if receiver.needsPair { return "Pairing expired" }
      if receiver.message == "Reconnecting" { return "Reconnecting" }
      if receiver.controlError.contains("unconfirmed") { return "Check tuning" }
      return "Mac offline"
    }
    if libraryPlaying { return "Mac connected" }
    if live { return "Live · " + (receiver.receivedAAC ? "AAC 256" : "Lossless") }
    return receiver.message == "Paired" ? "Ready" : receiver.message
  }

  private func transportAction() {
    if receiver.wanted { receiver.pause(); return }
    if unavailable {
      if receiver.needsPair { pairing = true }
      else { receiver.refresh(acknowledge: true) }
    } else {
      receiver.play()
    }
  }

  private var streamHeroTitle: String {
    receiver.song?.title ?? "Mac Audio"
  }

  private var streamHeroSubtitle: String {
    if let song = receiver.song, !song.album.isEmpty {
      return song.album + " · " + playbackStatus
    }
    return playbackStatus
  }

  private var spotifyButton: some View {
    Button {
      UIApplication.shared.open(URL(string: "spotify:")!) { opened in
        spotifyUnavailable = !opened
      }
    } label: {
      HStack(spacing: 6) {
        Text("Open Spotify")
        Image(systemName: "arrow.up.right").font(.caption2.weight(.semibold))
      }
      .font(.footnote.weight(.semibold))
      .foregroundStyle(B2.champagne)
      .padding(.horizontal, 16)
      .frame(minHeight: 38)
      .b2GlassCapsule()
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint("Open Spotify and select your Mac as the playback device")
    .alert("Play on your Mac", isPresented: $spotifyUnavailable) {
      Button("OK") {}
    } message: {
      Text("Open Spotify on the Mac. Select that Mac in Spotify Connect on this iPhone.")
    }
  }

  private func streamProfileEQPill(_ state: RemoteState) -> some View {
    HStack(spacing: 0) {
      Menu {
        ForEach(Reference.allCases, id: \.self) { base in
          Button { receiver.selectProfile(base) } label: {
            Label(base.fullName, systemImage: state.current.reference == base ? "checkmark" : "headphones")
          }
        }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "headphones").font(.caption.weight(.semibold)).foregroundStyle(B2.champagne)
          Text(state.current.reference.compactPillName)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .padding(.leading, 11)
        .padding(.trailing, 9)
        .frame(minHeight: 34)
        .contentShape(Rectangle())
      }
      .disabled(unavailable || receiver.editing)
      .accessibilityLabel("Headphone profile")
      .accessibilityValue(state.current.reference.fullName)

      Rectangle().fill(.white.opacity(0.24)).frame(width: 1, height: 15)

      Button { showEQ = true } label: {
        HStack(spacing: 4) {
          Image(systemName: "slider.horizontal.3").font(.caption.weight(.semibold))
          Text("EQ").font(.caption.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(receiver.isEdited(state) ? B2.champagne : .white)
        .padding(.leading, 9)
        .padding(.trailing, 11)
        .frame(minHeight: 34)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(unavailable)
      .accessibilityLabel("Sound and EQ")
      .accessibilityValue(receiver.isEdited(state) ? "Unsaved edits" : "")
    }
    .b2GlassCapsule(active: receiver.isEdited(state))
    .frame(minHeight: 44)
    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
  }

  private func topChrome(_ state: RemoteState?) -> some View {
    let reflow = size >= .xxLarge
    return VStack(spacing: 6) {
      HStack(spacing: 8) {
        if let openLibrary {
          Button { openLibrary() } label: {
            HStack(spacing: 6) {
              Image(systemName: "chevron.left")
                .font(.footnote.weight(.bold))
                .foregroundStyle(B2.champagne)
              Text("Stream")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Back to Library")
        } else {
          Text("Stream")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        Spacer(minLength: 4)
        if let state {
          if !reflow {
            streamProfileEQPill(state)
          }
          B2OnSwitch(
            isOn: !state.bypass,
            disabled: unavailable || receiver.editing
          ) {
            receiver.send(.compare(!state.bypass))
          }
        } else {
          Button {
            withAnimation(streamPageSpring) { showStreamSettings = true }
          } label: {
            Image(systemName: "gearshape")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(.white.opacity(0.92))
              .b2GlassCircle(size: 38)
              .frame(width: 44, height: 44)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Stream settings")
        }
      }
      if let state, reflow {
        HStack {
          streamProfileEQPill(state)
          Spacer(minLength: 0)
        }
      }
    }
    .padding(.horizontal, 18)
    .padding(.top, 6)
    .frame(maxWidth: 580)
  }

  private var recoveryMessage: String {
    if receiver.needsPair { return "Use a new invitation from your Mac" }
    if !receiver.controlError.isEmpty { return receiver.controlError }
    return "Showing last confirmed settings"
  }

  private var streamRecoveryRow: some View {
    HStack(spacing: 12) {
      Text(recoveryMessage)
        .font(.footnote)
        .foregroundStyle(B2.caution)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 4)
      Button(receiver.needsPair ? "Pair again" : "Retry") {
        if receiver.needsPair {
          showEQ = false
          pairing = true
        } else {
          receiver.refresh(acknowledge: true)
        }
      }
      .font(.footnote.weight(.semibold))
      .foregroundStyle(B2.champagne)
      .frame(minHeight: 44)
    }
    .padding(.horizontal, 14)
    .b2GlassCard(cornerRadius: 16, tintOpacity: 0.36)
  }

  private func pairedStage(_ state: RemoteState) -> some View {
    let showLiveBadge = live && !unavailable && !libraryPlaying
    return GeometryReader { geo in
      let usableWidth = min(580, geo.size.width)
      let side = min(size.isAccessibilitySize ? 180 : usableWidth - 92, max(168, geo.size.height - (libraryPlaying ? 390 : 346)), libraryPlaying ? 248 : 292)
      ScrollView {
        VStack(spacing: 0) {
          Spacer(minLength: 10)

          // Centerpiece artwork with lush hugging aura
          ZStack {
            B2ProceduralArt(seed: receiver.song?.title ?? "Midnight Horizon", side: side)
              .scaleEffect(1.20)
              .blur(radius: 34)
              .opacity(enhanced ? 0.78 : 0.24)
              .allowsHitTesting(false)
            B2ProceduralArt(seed: receiver.song?.title ?? "Midnight Horizon", side: side)
              .shadow(color: .black.opacity(0.38), radius: 18, y: 10)
              .overlay(alignment: .bottomTrailing) {
                if showLiveBadge {
                  HStack(spacing: 5) {
                    B2PlayingBars(meter: receiver.meter, active: true, height: 11)
                    Text("LIVE")
                      .font(.system(size: 10, weight: .bold, design: .rounded))
                      .foregroundStyle(B2.champagne)
                  }
                  .padding(.horizontal, 9)
                  .padding(.vertical, 5)
                  .b2GlassCapsule(active: true, interactive: false)
                  .padding(12)
                }
              }
          }

          Spacer(minLength: 16)

          Text(streamHeroTitle)
            .font(.title2.weight(.bold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(size.isAccessibilitySize ? 3 : 2)
            .minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)

          Text(streamHeroSubtitle)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(unavailable ? B2.caution : B2.muted)
            .multilineTextAlignment(.center)
            .lineLimit(size.isAccessibilitySize ? 3 : 2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)

          if showLiveBadge {
            Text("\(receiver.latency) ms · \(receiver.queued, specifier: "%.2f") s buffer")
              .font(.caption.monospacedDigit())
              .foregroundStyle(B2.subdued)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
              .padding(.horizontal, 12)
              .padding(.vertical, 5)
              .b2GlassCapsule(interactive: false)
              .padding(.top, 8)
          }

          if receiver.song != nil {
            TrackPosition(duration: receiver.songDuration, position: receiver.position, seek: receiver.seek, fullWidth: false, enhanced: enhanced)
              .padding(.top, 14)
          }

          if unavailable {
            streamRecoveryRow
              .padding(.top, 10)
          }

          Spacer(minLength: 14)

          if libraryPlaying && !unavailable {
            VStack(spacing: 6) {
              Button(action: transportAction) {
                Label("Listen to Mac", systemImage: "play.fill")
                  .font(.headline)
                  .lineLimit(1)
                  .minimumScaleFactor(0.8)
                  .foregroundStyle(B2.ink)
                  .padding(.horizontal, 16)
                  .frame(maxWidth: .infinity, minHeight: 50)
                  .background(
                    LinearGradient(colors: [.white, B2.ivory], startPoint: .top, endPoint: .bottom),
                    in: Capsule()
                  )
                  .shadow(color: B2.ivory.opacity(0.32), radius: 16, y: 4)
              }
              .buttonStyle(.plain)
              .accessibilityHint("Pause Library and start Stream")
              Text("Pauses Library playback")
                .font(.caption)
                .foregroundStyle(B2.subdued)
                .multilineTextAlignment(.center)
            }
          } else {
            Button(action: transportAction) {
              let icon = unavailable && !receiver.wanted
                ? "arrow.clockwise"
                : receiver.message == "Finished"
                  ? "arrow.counterclockwise"
                  : receiver.wanted ? "pause.fill" : "play.fill"
              Image(systemName: icon)
                .font(.system(size: 26, weight: .bold))
                .offset(x: icon == "play.fill" ? 2 : 0)
                .foregroundStyle(B2.ink)
                .frame(width: 68, height: 68)
                .background(
                  LinearGradient(
                    colors: enhanced ? [.white, B2.ivory, B2.champagne.opacity(0.85)] : [.white, Color(white: 0.90)],
                    startPoint: .top, endPoint: .bottom
                  ),
                  in: Circle()
                )
                .overlay(Circle().strokeBorder(.white.opacity(0.75), lineWidth: 1))
                .shadow(color: (enhanced ? B2.ivory : .white).opacity(enhanced ? 0.42 : 0.18), radius: 22, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(unavailable && !receiver.wanted ? "Reconnect" : receiver.wanted ? "Pause" : "Play")
          }

          if receiver.song == nil && !receiver.wanted && !unavailable && !libraryPlaying {
            spotifyButton.padding(.top, 14)
          }

          Spacer(minLength: 14)

          B2GlassGroup(spacing: 10) {
            HStack(spacing: 10) {
              StreamDetails(receiver: receiver)
              Spacer(minLength: 0)
              OutputPicker()
                .frame(width: 42, height: 42)
                .b2GlassCircle(size: 42)
                .frame(width: 44, height: 44)
                .accessibilityLabel("Audio output")
              Button { pairing = true } label: {
                Image(systemName: "macbook.and.iphone")
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(.white.opacity(0.9))
                  .b2GlassCircle(size: 42)
                  .frame(width: 44, height: 44)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel("Change Mac")
            }
          }
          .padding(.horizontal, 8)
          .padding(.bottom, libraryPlaying ? (size.isAccessibilitySize ? 130 : 22) : (size.isAccessibilitySize ? 96 : 18))
        }
        .padding(.horizontal, 20)
        .frame(width: usableWidth)
        .frame(maxWidth: .infinity, minHeight: geo.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
      .scrollClipDisabled()
    }
  }

  private var unpairedStage: some View {
    ScrollView {
      VStack(spacing: 18) {
        if receiver.pair == nil {
          VStack(spacing: 16) {
            if !receiver.pairingError.isEmpty {
              Text(receiver.pairingError).foregroundStyle(B2.caution)
            }
            SignalEmblem()
            Text("Listen beyond home")
              .font(PlayerType.heading)
              .multilineTextAlignment(.center)
            Text("Stream your Mac’s sound to iPhone with your AEQ tuning applied.")
              .font(.subheadline)
              .foregroundStyle(B2.muted)
              .multilineTextAlignment(.center)
            Button { pairing = true } label: {
              Text("Pair Mac")
                .font(.headline)
                .foregroundStyle(B2.ink)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(
                  LinearGradient(colors: [.white, B2.champagne], startPoint: .top, endPoint: .bottom),
                  in: Capsule()
                )
            }
            .buttonStyle(.plain)
          }
          .glass()

          VStack(alignment: .leading, spacing: 12) {
            Label("On your Mac", systemImage: "macbook").font(PlayerType.control).foregroundStyle(B2.champagne)
            Text("Open AEQ → Stream in the menu bar. Choose Start sharing and scan the QR code with your iPhone.")
              .font(.subheadline)
              .foregroundStyle(B2.muted)
          }
          .glass()
        } else if receiver.controlError.isEmpty && !receiver.needsPair {
          VStack(spacing: 16) {
            SignalEmblem()
            ProgressView()
              .tint(B2.champagne)
            Text("Connecting to Mac…")
              .font(PlayerType.heading)
            Text("Checking your saved AEQ Stream link.")
              .font(.subheadline)
              .foregroundStyle(B2.muted)
              .multilineTextAlignment(.center)
            Button { pairing = true } label: {
              Label("Change Mac or pair again", systemImage: "link")
                .font(PlayerType.control).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 46)
                .b2GlassCapsule()
            }.buttonStyle(.plain)
          }
          .glass()
        } else {
          VStack(spacing: 16) {
            SignalEmblem(disconnected: true)
            Text(receiver.needsPair ? "Pairing expired" : "Link saved · Mac offline").font(PlayerType.heading)
            Text("Make sure your Mac is awake and AEQ is sharing. Then try connecting again.")
              .font(.subheadline).foregroundStyle(B2.muted).multilineTextAlignment(.center)
            if !receiver.needsPair {
              Button { receiver.refresh(acknowledge: true) } label: {
                Label("Reconnect", systemImage: "arrow.clockwise")
                  .font(.headline).foregroundStyle(B2.ink)
                  .frame(maxWidth: .infinity, minHeight: 48)
                  .background(B2.champagne, in: Capsule())
              }.buttonStyle(.plain)
            }
            Button { pairing = true } label: {
              Label("Change Mac or pair again", systemImage: "link")
                .font(PlayerType.control).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 46)
                .b2GlassCapsule()
            }.buttonStyle(.plain)
          }
          .glass()
        }
      }
      .padding(20)
      .frame(maxWidth: 580)
      .frame(maxWidth: .infinity)
    }
  }

  private func streamEQSheet(_ state: RemoteState) -> some View {
    let tone = draft ?? state.current
    let rate = state.tuningRate(songRate: receiver.songRate)
    let edited = receiver.isEdited(state)
    let reflow = size >= .xxLarge
    let saved = (remembered == state.current.phone || PhoneTone.profile(state.current.reference) == state.current.phone)
      && !edited && draft == nil && !receiver.editing
    var factory = RemoteState.Tuning.flat
    factory.preset = state.current.preset
    let macSaved = state.saved ?? .flat
    let g = tone.reference.gains(tone.bass, tone.presence, tone.air)
    let trim = pa_trim_db(rate, g.number, g.bass, g.presence, g.air)
    let trimText = (trim < -0.05 ? "−" : "") + abs(trim).formatted(.number.precision(.fractionLength(0...1)))
    let actions = HStack(spacing: 10) {
      Menu {
        if let previous = receiver.previous, previous != state.current {
          Button("Undo · " + previous.reference.name, systemImage: "arrow.uturn.backward") {
            receiver.replace(state, with: previous, label: "Undo")
          }
        }
        Button("Restore \(state.current.reference.fullName) defaults", systemImage: "headphones") {
          receiver.replace(state, with: factory, label: "Factory")
        }
        .disabled(state.current == factory)
        Button("Restore Mac EQ", systemImage: "arrow.counterclockwise") {
          receiver.replace(state, with: macSaved, label: "Restore")
        }
        .disabled(state.current == macSaved)
        Button("Reset to Flat", systemImage: "minus") {
          receiver.replace(state, with: .flat, label: "Reset")
        }
        .disabled(state.current == .flat)
      } label: {
        HStack(spacing: 5) {
          Text("Reset")
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
          Image(systemName: "chevron.up.chevron.down")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(B2.muted)
        }
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 16)
        .frame(maxWidth: reflow ? .infinity : nil, minHeight: 44)
        .b2GlassCapsule()
      }
      .disabled(unavailable || receiver.editing || state.bypass)

      if !reflow { Spacer() }

      Button {
        receiver.remember(state.current.phone)
        remembered = PhoneTone.profile(state.current.reference)
      } label: {
        Text(saved ? "Saved" : "Save")
          .font(.subheadline.weight(.bold))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .foregroundStyle(saved ? B2.champagne : B2.ink)
          .padding(.horizontal, 22)
          .frame(maxWidth: reflow ? .infinity : nil, minHeight: 44)
          .background(
            saved
              ? AnyShapeStyle(Color.white.opacity(0.10))
              : AnyShapeStyle(LinearGradient(colors: [.white, B2.champagne], startPoint: .top, endPoint: .bottom)),
            in: Capsule()
          )
      }
      .buttonStyle(.plain)
      .disabled(state.bypass || draft != nil || unavailable || receiver.editing || saved)
    }

    return ZStack {
      B2AmbientBackdrop(seed: receiver.song?.title ?? "Midnight Horizon", intensity: 0.92, enhanced: !state.bypass)
      VStack(spacing: 0) {
        VStack(spacing: 6) {
          HStack(spacing: 8) {
            Text("Sound & EQ")
              .font(.title3.weight(.bold))
              .foregroundStyle(.white)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
            Button { showTrimInfo = true } label: {
              Image(systemName: "info.circle")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(B2.champagne)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Input trim and EQ info")
            .accessibilityValue("Input trim \(trimText) dB")
            .popover(isPresented: $showTrimInfo, arrowEdge: .bottom) {
              VStack(alignment: .leading, spacing: 10) {
                Text(tone.reference.fullName).font(PlayerType.control)
                Text("Input trim " + trimText + " dB").font(.subheadline.monospacedDigit()).foregroundStyle(B2.champagne)
                Text("Bass, Presence and Air add to the preset. The solid curve shows your EQ; the dashed curve shows the combined headphone response.")
                Text("AEQ leaves room for boosted frequencies so On and Off compare at matched loudness.")
                Text("Tap a value for fine adjustment, or double-tap it to reset that band.").foregroundStyle(B2.champagne)
              }
              .font(.footnote)
              .lineLimit(nil)
              .fixedSize(horizontal: false, vertical: true)
              .padding(18)
              .frame(idealWidth: 290, maxWidth: 330)
              .foregroundStyle(.white)
              .presentationBackground(Color(red: 0.085, green: 0.11, blue: 0.15))
              .presentationCompactAdaptation(.popover)
            }
            Spacer(minLength: 4)
            if !reflow {
              B2OnSwitch(isOn: !state.bypass, disabled: unavailable || receiver.editing) {
                receiver.send(.compare(!state.bypass))
              }
            }
            Button { showEQ = false } label: {
              Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))
                .b2GlassCircle(size: 36)
                .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Sound and EQ")
          }
          if reflow {
            HStack {
              Spacer()
              B2OnSwitch(isOn: !state.bypass, disabled: unavailable || receiver.editing) {
                receiver.send(.compare(!state.bypass))
              }
            }
          }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)

        ScrollView {
          VStack(spacing: 14) {
            if unavailable {
              streamRecoveryRow
            }

            EQTrace(
              current: state.current,
              bypass: state.bypass,
              rate: rate,
              draft: draft ?? receiver.pending?.current,
              chartHeight: 224,
              activeBand: adjustingBand ?? fineBand,
              caption: "Response",
              locked: unavailable || (receiver.editing && draft == nil),
              onDragBand: { key, value, final in
                guard !unavailable, !state.bypass else { return }
                var changed = draft ?? state.current
                switch key {
                case "bass": changed.bass = value
                case "presence": changed.presence = value
                case "air": changed.air = value
                default: return
                }
                if final {
                  draft = nil
                  adjustingBand = nil
                  receiver.adjust(changed, name: key.capitalized, final: true)
                } else {
                  draft = changed
                  adjustingBand = key.capitalized
                  receiver.adjust(changed, name: key.capitalized, final: false)
                }
              },
              onCancelDrag: {
                draft = nil
                adjustingBand = nil
              }
            )
            .padding(14)
            .b2GlassCard(cornerRadius: 22, tintOpacity: 0.36, brightRim: true, warmRim: !state.bypass)
            .disabled(unavailable || state.bypass)

            VStack(spacing: 2) {
              ForEach([ToneField.bass, .presence, .air, .width, .space, .boost], id: \.self) { field in
                ToneSlider(
                  name: field.rawValue,
                  current: tone[keyPath: field.path],
                  fineBand: $fineBand,
                  bypass: state.bypass,
                  preview: { value in
                    var changed = tone
                    changed[keyPath: field.path] = value
                    draft = changed
                    adjustingBand = field.rawValue.capitalized
                    receiver.adjust(changed, name: field.rawValue.capitalized, final: false)
                  },
                  endPreview: { draft = nil; adjustingBand = nil },
                  commit: { value in
                    var changed = tone
                    changed[keyPath: field.path] = value
                    receiver.adjust(changed, name: field.rawValue.capitalized, final: true)
                  }
                )
              }
              DisclosureGroup(isExpanded: $showMoreControls) {
                ToneSlider(
                  name: "crossfeed",
                  current: tone.crossfeed,
                  fineBand: $fineBand,
                  bypass: state.bypass,
                  preview: { value in
                    var changed = tone
                    changed.crossfeed = value
                    draft = changed
                    receiver.adjust(changed, name: "Crossfeed", final: false)
                  },
                  endPreview: { draft = nil },
                  commit: { value in
                    var changed = tone
                    changed.crossfeed = value
                    receiver.adjust(changed, name: "Crossfeed", final: true)
                  }
                )
              } label: {
                Text("Crossfeed")
                  .font(.footnote.weight(.medium))
                  .foregroundStyle(B2.muted)
                  .frame(minHeight: 38)
              }
              .tint(B2.champagne)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .b2GlassCard(cornerRadius: 22, tintOpacity: 0.36)
            .disabled(unavailable || state.bypass)

            if reflow {
              actions.padding(.top, 4)
            }
          }
          .padding(.horizontal, 18)
          .padding(.bottom, 20)
        }
        .safeAreaInset(edge: .bottom) {
          if !reflow {
            actions
              .padding(.horizontal, 18)
              .padding(.vertical, 12)
          }
        }
      }
    }
    .preferredColorScheme(.dark)
    .presentationDragIndicator(.visible)
    .onDisappear {
      draft = nil
      adjustingBand = nil
      fineBand = nil
    }
  }

  private var streamSettingsPage: some View {
    ZStack {
      B2AmbientBackdrop(seed: receiver.song?.title ?? "Midnight Horizon", intensity: 0.94, enhanced: enhanced)
      VStack(spacing: 0) {
      HStack {
        Button {
          withAnimation(streamPageSpring) { showStreamSettings = false }
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "chevron.left").font(.footnote.weight(.bold))
            Text("Stream").font(.subheadline.weight(.semibold))
          }
          .foregroundStyle(.white)
          .padding(.horizontal, 14)
          .frame(height: 36)
          .b2GlassCapsule()
          .frame(minHeight: 44)
        }
        .buttonStyle(.plain)

        Spacer()
        Text("Settings").font(.headline.weight(.semibold)).foregroundStyle(.white)
        Spacer()
        Color.clear.frame(width: 80, height: 1)
      }
      .padding(.horizontal, 18)
      .padding(.top, 4)
      .padding(.bottom, 8)

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 20) {
          if let openLibrary {
            VStack(alignment: .leading, spacing: 8) {
              Text("SOURCE")
                .font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(B2.muted).padding(.horizontal, 6)
              VStack(spacing: 0) {
                Button {
                  withAnimation(streamPageSpring) { showStreamSettings = false }
                  openLibrary()
                } label: {
                  HStack(spacing: 12) {
                    Image(systemName: "music.note.list")
                      .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.84))
                      .frame(width: 32, height: 32)
                      .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                      Text("Library").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                      Text("Owned lossless catalog").font(.caption).foregroundStyle(B2.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(B2.subdued)
                  }
                  .padding(.horizontal, 14).padding(.vertical, 11).frame(minHeight: 54).contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 56).padding(.trailing, 14)

                HStack(spacing: 12) {
                  Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(B2.champagne)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                  VStack(alignment: .leading, spacing: 2) {
                    Text("Mac Stream").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text(playbackStatus).font(.caption).foregroundStyle(B2.muted)
                  }
                  Spacer()
                  Image(systemName: "checkmark.circle.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(B2.champagne)
                }
                .padding(.horizontal, 14).padding(.vertical, 11).frame(minHeight: 54)
              }
              .padding(.vertical, 4)
              .b2GlassCard(cornerRadius: 22, tintOpacity: 0.36)
            }
          }

          VStack(alignment: .leading, spacing: 8) {
            Text("EXPERIENCE")
              .font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(B2.muted).padding(.horizontal, 6)
            HStack(spacing: 12) {
              Image(systemName: "capsule")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(B2.champagne)
                .frame(width: 32, height: 32)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
              VStack(alignment: .leading, spacing: 2) {
                Text(showLiveActivity && activity.unavailable ? "Live Activity Unavailable" : "Show Live Activity")
                  .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Text("Dynamic Island & Lock Screen player").font(.caption).foregroundStyle(B2.muted)
              }
              Spacer()
              B2OnSwitch(isOn: showLiveActivity, disabled: false) { showLiveActivity.toggle() }
            }
            .padding(.horizontal, 14).padding(.vertical, 11).frame(minHeight: 54)
            .b2GlassCard(cornerRadius: 22, tintOpacity: 0.36)
          }

          VStack(alignment: .leading, spacing: 8) {
            Text("CONNECTION")
              .font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(B2.muted).padding(.horizontal, 6)
            Button {
              withAnimation(streamPageSpring) { showStreamSettings = false }
              pairing = true
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "macbook.and.iphone")
                  .font(.system(size: 15, weight: .semibold)).foregroundStyle(B2.champagne)
                  .frame(width: 32, height: 32)
                  .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                  Text("Pair Mac").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                  Text("Scan QR code from AEQ on Mac").font(.caption).foregroundStyle(B2.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(B2.subdued)
              }
              .padding(.horizontal, 14).padding(.vertical, 11).frame(minHeight: 54).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .b2GlassCard(cornerRadius: 22, tintOpacity: 0.36)
          }
        }
        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 44)
      }
    }
    }
  }

  var body: some View {
    ZStack {
      B2AmbientBackdrop(seed: receiver.song?.title ?? "Midnight Horizon", intensity: 0.96, enhanced: enhanced)
      VStack(spacing: 0) {
        topChrome(receiver.displayState)
        if let state = receiver.displayState {
          pairedStage(state)
        } else {
          unpairedStage
        }
      }
      .scaleEffect(showStreamSettings && !reduceMotion ? 0.96 : 1.0)
      .opacity(showStreamSettings ? 0.28 : 1.0)
      .allowsHitTesting(!showStreamSettings)

      if showBottomScrim && !showStreamSettings {
        B2BottomDockScrim(height: 150)
          .zIndex(1)
      }

      if showStreamSettings {
        streamSettingsPage
          .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
          .zIndex(2)
      }
    }
    .animation(streamPageSpring, value: showStreamSettings)
    .sheet(isPresented: $showEQ) {
      if let state = receiver.displayState {
        streamEQSheet(state)
      }
    }
    .onChange(of: receiver.pair) { _, _ in remembered = nil; showEQ = false }
    .onAppear { if receiver.state == nil { receiver.refresh() } }
    .refreshable { receiver.refresh(acknowledge: true) }
  }
}

private enum ToneField: String, CaseIterable {
  case bass, presence, air, width, crossfeed, space, boost
  var path: WritableKeyPath<RemoteState.Tuning, Double> {
    switch self {
    case .bass: return \.bass
    case .presence: return \.presence
    case .air: return \.air
    case .width: return \.width
    case .crossfeed: return \.crossfeed
    case .space: return \.space
    case .boost: return \.boost
    }
  }
}

// MARK: - Horizontal Pan / Tap Gesture Recognizer

struct HorizontalAdjustment: UIViewRepresentable {
  let preview: (CGFloat?) -> Void
  let commit: (CGFloat) -> Void
  var tapToSeek = false

  func makeCoordinator() -> Handler { Handler(self) }

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.backgroundColor = .clear
    let handler = context.coordinator
    let pan = UIPanGestureRecognizer(target: handler, action: #selector(Handler.move(_:)))
    pan.delegate = handler
    pan.maximumNumberOfTouches = 1
    view.addGestureRecognizer(pan)
    if tapToSeek {
      let tap = UITapGestureRecognizer(target: handler, action: #selector(Handler.tap(_:)))
      tap.require(toFail: pan)
      view.addGestureRecognizer(tap)
    }
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    context.coordinator.action = self
    view.isUserInteractionEnabled = context.environment.isEnabled
  }

  @MainActor
  final class Handler: NSObject, UIGestureRecognizerDelegate {
    var action: HorizontalAdjustment
    init(_ action: HorizontalAdjustment) { self.action = action }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
      guard let pan = gesture as? UIPanGestureRecognizer else { return false }
      let v = pan.velocity(in: pan.view)
      return abs(v.x) > abs(v.y)
    }

    @objc func tap(_ gesture: UITapGestureRecognizer) {
      action.commit(gesture.location(in: gesture.view).x)
    }

    @objc func move(_ gesture: UIPanGestureRecognizer) {
      let x = gesture.location(in: gesture.view).x
      switch gesture.state {
      case .began, .changed: action.preview(x)
      case .ended:
        action.commit(x)
        action.preview(nil)
      case .cancelled, .failed: action.preview(nil)
      default: break
      }
    }
  }
}

// MARK: - B2 Sleek Warm-Champagne Tone Slider

struct ToneSlider: View {
  let name: String
  let current: Double
  @Binding var fineBand: String?
  let bypass: Bool
  var resetValue: Double? = nil
  var preview: ((Double) -> Void)? = nil
  var endPreview: (() -> Void)? = nil
  var commit: (Double) -> Void
  @State private var draft: Double?
  @Environment(\.dynamicTypeSize) var size

  private var fine: Bool { fineBand == name.capitalized }
  private var defaultValue: Double { resetValue ?? (name == "width" ? 1 : 0) }

  private func preciseValue(_ text: String, range: ClosedRange<Double>, step: Double) -> some View {
    let stacked = size >= .xxLarge
    let layout = stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 6))
    return layout {
      Text(name.capitalized).font(PlayerType.band).foregroundStyle(B2.champagne)
        .frame(width: stacked ? nil : 72, height: 44, alignment: .leading)
        .lineLimit(1).minimumScaleFactor(0.8).accessibilityHidden(true)
      HStack(spacing: 4) {
        HStack(spacing: 0) {
          ForEach([-1, 0, 1], id: \.self) { direction in
            if direction == 0 {
              Text(text).font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(.white)
                .frame(maxWidth: .infinity).lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityRepresentation {
                  Slider(value: Binding(get: { current }, set: { commit($0) }), in: range, step: step) {
                    Text(name.capitalized)
                  }.accessibilityValue(Text(text))
                }
            } else {
              let change = Double(direction) * step
              let target = min(range.upperBound, max(range.lowerBound, ((current + change) / step).rounded() * step))
              Button { commit(target) } label: {
                Image(systemName: direction < 0 ? "minus" : "plus")
                  .font(.body.weight(.semibold)).foregroundStyle(B2.champagne)
                  .frame(width: 44, height: 44).contentShape(Rectangle())
              }.accessibilityLabel((direction < 0 ? "Decrease " : "Increase ") + name.capitalized)
                .disabled(target == current).opacity(target == current ? 0.4 : 1)
            }
          }
        }.background { Capsule().fill(B2.champagne.opacity(0.14)).padding(.vertical, 3) }
        Button { fineBand = nil } label: {
          Image(systemName: "checkmark").font(.subheadline.bold()).foregroundStyle(B2.ink)
            .frame(width: 32, height: 32).background(B2.champagne, in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Done adjusting " + name.capitalized)
      }
    }.buttonStyle(.plain)
  }

  private func readoutGesture() -> some Gesture {
    TapGesture(count: 2).onEnded { commit(defaultValue) }
      .exclusively(before: TapGesture().onEnded { fineBand = name.capitalized })
  }

  var body: some View {
    let db = ["bass", "presence", "air", "gain"].contains(name)
    let range = name == "gain" ? -24.0...0.0 : db ? -6.0...6.0 : name == "width" ? 0.5...1.5 : 0.0...1.0
    let span = range.upperBound - range.lowerBound
    let step = db ? 0.25 : 0.01
    let value = draft ?? current
    let isNonDefault = abs(value - defaultValue) > 0.001
    let label = db ? decibels(value) : value.formatted(.percent.precision(.fractionLength(0)))
    let stacked = size >= .xxLarge
    let layout = stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
    layout {
      HStack {
        Text(name.capitalized)
          .font(.footnote.weight(.medium))
          .foregroundStyle(draft != nil ? B2.champagne : .white.opacity(0.90))
          .frame(width: stacked ? nil : 68, alignment: .leading)
          .lineLimit(1).minimumScaleFactor(0.82)
        if stacked {
          Spacer(minLength: 4)
          Text(label).font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(B2.champagne)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(B2.champagne.opacity(0.14), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
            .gesture(readoutGesture())
        }
      }
      GeometryReader { geo in
        let length = max(1, geo.size.width - 20)
        let x = 10 + length * (value - range.lowerBound) / span
        let neutral = 10 + length * (defaultValue - range.lowerBound) / span
        ZStack(alignment: .leading) {
          Capsule().fill(.white.opacity(0.16)).frame(height: 3.5).padding(.horizontal, 10)
          Capsule()
            .fill(
              LinearGradient(
                colors: [B2.champagneWarm, B2.champagne, B2.ivory],
                startPoint: .leading, endPoint: .trailing
              )
            )
            .frame(width: max(0, abs(x - neutral)), height: 3.5)
            .shadow(color: B2.champagne.opacity(0.45), radius: 4)
            .offset(x: min(x, neutral))
          Rectangle().fill(.white.opacity(0.38)).frame(width: 1, height: 14).offset(x: neutral)
          Circle()
            .fill(
              LinearGradient(
                colors: [.white, B2.ivory, B2.champagneDeep],
                startPoint: .top, endPoint: .bottom
              )
            )
            .frame(width: 19, height: 19)
            .overlay {
              if isNonDefault {
                Circle().fill(B2.ink.opacity(0.65)).frame(width: 4.5, height: 4.5)
              }
            }
            .shadow(color: isNonDefault ? B2.champagne.opacity(0.48) : .black.opacity(0.45), radius: 4, y: 1)
            .offset(x: x - 9.5)
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .overlay {
          let convert = { (px: CGFloat) -> Double in
            let fraction = min(1, max(0, (px - 10) / length))
            let change = ((range.lowerBound + fraction * span) / step).rounded() * step
            return change == 0 ? 0 : change
          }
          HorizontalAdjustment(preview: { px in
            draft = px.map(convert)
            if let draft { preview?(draft) }
          }, commit: { px in commit(convert(px)) })
        }
      }
      .frame(height: 44)
      .onChange(of: draft) { _, val in if val == nil { endPreview?() } }

      if !stacked {
        Canvas { context, bounds in
          let text = Text(label)
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(isNonDefault ? B2.champagne : B2.muted)
          let resolved = context.resolve(text)
          let measured = resolved.measure(in: CGSize(width: 240, height: 44))
          let scale = min(1, (bounds.width - 8) / max(1, measured.width))
          context.translateBy(x: bounds.width / 2, y: bounds.height / 2)
          context.scaleBy(x: scale, y: scale)
          context.draw(resolved, at: .zero, anchor: .center)
        }
        .frame(width: 74, height: 44)
        .background {
          Capsule()
            .fill(draft != nil ? B2.champagne.opacity(0.22) : Color.white.opacity(0.07))
            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.7))
            .padding(.vertical, 8)
        }
        .contentShape(Rectangle())
        .gesture(readoutGesture())
      }
    }
    .accessibilityRepresentation {
      Slider(value: Binding(get: { value }, set: { commit($0) }), in: range, step: step) {
        Text(name.capitalized)
      }
      .accessibilityValue(Text(label))
      .accessibilityAction(named: "Fine adjustment") { fineBand = name.capitalized }
      .accessibilityAction(named: "Reset") { commit(defaultValue) }
    }
    .compositingGroup()
    .opacity(fine ? 0 : bypass ? 0.45 : 1)
    .allowsHitTesting(!fine)
    .accessibilityHidden(fine)
    .overlay {
      if fine { preciseValue(label, range: range, step: step) }
    }
  }
}
