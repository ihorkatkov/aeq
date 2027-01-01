import AVFoundation
import Combine
import MediaPlayer
import Security

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

@MainActor
final class Receiver: ObservableObject {
  @Published var pair = Pair.load()
  let meter = AudioLevelMeter()
  private struct MeterSlice {
    var startSample: Int64
    var endSample: Int64
    var bands: [Float]
    var rms: Float
  }
  private var meterAnalyzer: AudioBandAnalyzer?
  private var meterRate: Double = 0
  private var meterSmoother = AudioBandSmoother()
  private var meterSlices: [MeterSlice] = []
  private var scheduledFrames: Int64 = 0
  private var meterTimer: Timer?
  @Published var state: RemoteState? {
    didSet { if let state { lastConfirmed = state } }
  }
  // A dropout may invalidate a write revision. Only the presentation can
  // fall back to this snapshot, and it never crosses a pairing boundary.
  private var lastConfirmed: RemoteState?
  var displayState: RemoteState? { pending ?? state ?? lastConfirmed }
  var controlsUnavailable: Bool { state == nil || needsPair || !controlError.isEmpty }
  @Published var message = "Paired"
  @Published private(set) var song: LibrarySong?
  private var playedBlocks = 0
  private var blockDuration = 0.25
  @Published private(set) var songDuration = 0.0
  @Published private(set) var songRate: Double?
  private var hasPublished = false
  var position: Double {
    message == "Finished" ? songDuration : min(songDuration, Double(playedBlocks) * blockDuration)
  }
  var canSeek: Bool { song != nil && songDuration > 0 }

  func seek(_ seconds: Double) {
    guard canSeek, seconds.isFinite else { return }
    let resume = wanted
    pause()
    if seconds >= songDuration {
      playedBlocks = 0
      message = "Finished"
    } else {
      playedBlocks = Int(max(0, seconds) / blockDuration)
      message = "Paused"
      if resume { play() }
    }
    publish(false)
  }

  @Published var wanted = false
  @Published private(set) var dataSaver = UserDefaults.standard.bool(forKey: "AEQ.dataSaver")
  @Published private(set) var receivedAAC = false

  func chooseDataSaver(_ enabled: Bool) {
    guard enabled != dataSaver else { return }
    let resume = wanted
    if resume { pause() }
    dataSaver = enabled
    UserDefaults.standard.set(enabled, forKey: "AEQ.dataSaver")
    if resume { play() }
  }
  @Published var queued = 0.0
  @Published var latency = 0
  @Published var pending: RemoteState?
  var editing: Bool { pending != nil }
  @Published var controlError = ""
  @Published var pairingError = ""
  private var failedChange: String?
  @Published var needsPair = false
  @Published private(set) var previous: RemoteState.Tuning?
  private var drafts: [Reference: RemoteState.Tuning] = [:]
  private var transaction: Task<Void, Never>?

  func isEdited(_ state: RemoteState) -> Bool {
    let base = state.current.reference
    return state.current.phone != RemoteState.Tuning.profile(
      base, fallback: state.profiles?[base.rawValue] ?? state.saved).phone
  }

  func replace(_ state: RemoteState, with next: RemoteState.Tuning, label: String) {
    guard !editing, !controlsUnavailable, self.state?.revision == state.revision else { return }
    if state.current != next { previous = state.current }
    if state.current.reference != next.reference {
      drafts[state.current.reference] = isEdited(state) ? state.current : nil
    }
    send(.tone(next, label))
  }

  func remember(_ phone: PhoneTone) {
    phone.remember()
    drafts[phone.reference] = nil
  }

  /// Select a headphone preset for Mac Stream, or push a canonical resync when re-selecting
  /// the already-active preset (`!state.bypass`).
  ///
  /// Re-selecting the active preset intentionally discards any unsaved local Stream draft for
  /// `base` and pushes the iPhone's canonical profile to Mac via `POST /control`, replacing live
  /// Mac adjustments in strict fallback order:
  /// 1) Synced Library Headphone Default (`libraryPlayer?.headphoneDefaults[base]`),
  /// 2) Locally saved `PhoneTone.profile(base)`,
  /// 3) Mac-reported `state.profiles[base]` or `state.saved`,
  /// 4) Factory baseline for `base`.
  @discardableResult
  func selectProfile(_ base: Reference) -> Task<Void, Never>? {
    guard let state, !editing, !controlsUnavailable else { return nil }
    let reselectingCurrent = base == state.current.reference && !state.bypass
    let syncedDefault = libraryPlayer?.headphoneDefaults[base]
    let syncedTuning: RemoteState.Tuning? = {
      guard let hp = syncedDefault, hp.valid else { return nil }
      let v = hp.values
      return RemoteState.Tuning(preset: base.rawValue, bass: v.bass, presence: v.presence,
                                air: v.air, width: v.width, crossfeed: v.crossfeed,
                                space: v.space, boost: v.boost)
    }()
    let fallback = syncedTuning ?? state.profiles?[base.rawValue] ?? state.saved
    let next: RemoteState.Tuning
    if reselectingCurrent {
      drafts[base] = nil
      next = syncedTuning ?? .profile(base, fallback: state.profiles?[base.rawValue] ?? state.saved)
    } else {
      next = drafts[base] ?? (syncedTuning ?? .profile(base, fallback: fallback))
    }
    replace(state, with: next, label: base.fullName)
    return transaction
  }

  private(set) var ownsPlayback = false
  weak var librarySession: LibrarySession?
  weak var libraryPlayer: OwnedPlayer?

  func yieldToLibrary() {
    ownsPlayback = false
    pause()
    hasPublished = false
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
  }
  private var interruption = PhoneInterruption()
  private var task: Task<Void, Never>?
  private var epoch = UUID()
  private var engine: AVAudioEngine?
  private var node: AVAudioPlayerNode?
  private var target = 0.6
  private var subscriptions = Set<AnyCancellable>()
  private let http = URLSession(
    configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
  private let session = AVAudioSession.sharedInstance()
  private enum Failure: Error { case unauthorized, offline, changed, unsupported, missing, losslessUnavailable }

  init() {
    let notifications = NotificationCenter.default
    notifications.publisher(for: AVAudioSession.interruptionNotification).receive(
      on: DispatchQueue.main
    ).sink { [weak self] event in
      guard let self else { return }
      if event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        == AVAudioSession.InterruptionType.began.rawValue
      {
        guard self.wanted else { return }
        let route = PhoneRoute.current()
        self.pause()
        self.interruption.began(on: route)
      } else if event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        == AVAudioSession.InterruptionType.ended.rawValue, self.interruption.resumeIfAllowed(event)
      {
        self.play()
      }
    }.store(in: &subscriptions)
    notifications.publisher(for: AVAudioSession.routeChangeNotification).receive(
      on: DispatchQueue.main
    ).sink { [weak self] event in
      guard let self, let raw = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
      else { return }
      if raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
        self.interruption.cancel()
        guard self.wanted else { return }
        self.pause()
        self.message = "Output disconnected"
      } else if self.wanted && raw == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue {
        self.pause()
        self.play()
      }
    }.store(in: &subscriptions)
  }

  private func request(_ path: String, _ pair: Pair, after: Int? = nil, body: Data? = nil)
    async throws -> (Data, HTTPURLResponse)
  {
    var req = URLRequest(
      url: pair.url.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData,
      timeoutInterval: 4)
    req.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
    if path == "audio" || path.hasPrefix("song/") {
      req.setValue((dataSaver ? "audio/aac, " : "") + LosslessAudio.contentType, forHTTPHeaderField: "Accept")
      if LosslessAudio.mesh != nil { req.setValue("lzmesh", forHTTPHeaderField: "X-AEQ-Compression") }
    }
    if let after { req.setValue(String(after), forHTTPHeaderField: "X-After") }
    if let body {
      req.httpMethod = "POST"
      req.httpBody = body
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await http.data(for: req)
    try Task.checkCancellation()
    guard let response = response as? HTTPURLResponse else { throw Failure.offline }
    switch response.statusCode {
    case 200: return (data, response)
    case 401: throw Failure.unauthorized
    case 404: throw Failure.missing
    case 422: throw Failure.unsupported
    case 409: throw Failure.changed
    default: throw Failure.offline
    }
  }

  func library() async throws -> [LibrarySong] {
    guard let pair else { throw Failure.offline }
    let (data, _) = try await request("library", pair)
    guard pair == self.pair else { throw Failure.changed }
    return try JSONDecoder().decode([LibrarySong].self, from: data)
  }

  func select(_ track: LibrarySong?) {
    pause()
    song = track
    playedBlocks = 0
    songDuration = 0
    songRate = nil
    message = "Ready"
    hasPublished = false
    if ownsPlayback { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    guard let track, let pair else { return }
    // Read only the header of the selected file. Browsing a large folder
    // should not open every file or download any audio before Play.
    Task {
      do {
        let (data, _) = try await request("track/" + track.id.uuidString, pair)
        let info = try JSONDecoder().decode(SongMetadata.self, from: data)
        guard info.valid else { throw Failure.unsupported }
        guard self.pair == pair, song == track, songDuration == 0 else { return }
        blockDuration = info.blockDuration
        songRate = info.rate
        songDuration = info.duration
      } catch {
        guard self.pair == pair, song == track, !wanted, songDuration == 0 else { return }
        message = "Duration unavailable"
      }
    }
  }

  func connect(_ next: Pair) {
    guard next.save() else {
      pairingError = "Keychain unavailable"
      return
    }
    select(nil)
    pairingError = ""
    failedChange = nil
    message = "Paired"
    pending = nil
    finalAdjustment = nil
    pair = next
    drafts.removeAll()
    previous = nil
    lastConfirmed = nil
    state = nil
    controlError = ""
    needsPair = false
    refresh()
  }

  func refresh(acknowledge: Bool = false) {
    #if DEBUG && targetEnvironment(simulator)
    if CommandLine.arguments.contains("--qa-live") || CommandLine.arguments.contains("--qa-switch") || CommandLine.arguments.contains("--qa-b2") { return }
    #endif
    if acknowledge { failedChange = nil }
    guard let pair else { return }
    Task {
      let previous = state?.revision
      do {
        let (data, _) = try await request("status", pair)
        guard self.pair == pair, state?.revision == previous, !editing else { return }
        state = try RemoteState.decode(data)
        needsPair = false
        controlError = failedChange.map { "\($0) unconfirmed. Updated." } ?? ""
      } catch {
        if self.pair == pair, state?.revision == previous, !editing {
          needsPair = (error as? Failure) == .unauthorized
          controlError =
            needsPair
            ? "Pairing expired"
            : failedChange.map { "Couldn’t confirm \($0). Showing last settings." } ?? "Mac unavailable"
        }
      }
    }
  }

  enum Edit {
    case tone(RemoteState.Tuning, String)
    case compare(Bool)
    case mute(Bool)
  }

  private var lastAdjustment = -1.0
  private var finalAdjustment: Edit?

  /// Bound preview traffic and never race two writes against the same Mac revision.
  func adjust(_ tone: RemoteState.Tuning, name: String, final: Bool) {
    guard !controlsUnavailable, failedChange == nil else { return }
    let edit = Edit.tone(tone, name)
    if editing {
      if final { finalAdjustment = edit }
      return
    }
    let now = ProcessInfo.processInfo.systemUptime
    if !final && now - lastAdjustment < 0.16 { return }
    if state?.current == tone && state?.bypass == false { return }
    lastAdjustment = now
    send(edit)
  }

  func send(_ edit: Edit) {
    guard let state, let pair, !editing, !controlsUnavailable else { return }
    var next = state
    var command: [String: Any] = [
      "revision": state.revision, "expires": Date().timeIntervalSince1970 + 4,
    ]
    let label: String
    switch edit {
    case .tone(let tone, let name):
      next.current = tone
      next.bypass = false
      command["op"] = "preview"
      guard let data = try? JSONEncoder().encode(tone) else { return }
      command["patch"] = try? JSONSerialization.jsonObject(with: data)
      label = name
    case .compare(let original):
      next.bypass = original
      command["op"] = "compare"
      command["original"] = original
      label = "Compare"
    case .mute(let muted):
      next.muted = muted
      command["op"] = "mute"
      command["original"] = muted
      label = "Mute"
    }
    pending = next
    transaction = Task {
      defer {
        if pending?.revision == state.revision {
          pending = nil
          if let edit = finalAdjustment {
            finalAdjustment = nil
            if failedChange == nil && self.pair == pair { send(edit) }
          }
        }
      }
      do {
        let body = try JSONSerialization.data(withJSONObject: command)
        let (data, _) = try await request("control", pair, body: body)
        guard self.pair == pair else { return }
        self.state = try RemoteState.decode(data)
        failedChange = nil
        controlError = ""
      } catch {
        guard self.pair == pair else { return }
        controlError = "\(label) unconfirmed"
        failedChange = label
        refresh()
      }
    }
  }

  func pause() {
    if ownsPlayback { librarySession?.cancelStart() }
    interruption.cancel()
    guard wanted || engine != nil else { return }
    task?.cancel()
    task = nil
    wanted = false
    let wasPlaying = engine != nil
    reset()
    message = "Paused"
    publish(false)
    if wasPlaying { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
  }
  private func reset() {
    epoch = UUID()
    meterTimer?.invalidate()
    meterTimer = nil
    meterSlices.removeAll()
    meterAnalyzer?.reset()
    meterSmoother.reset()
    scheduledFrames = 0
    meter.reset()
    node?.stop()
    engine?.stop()
    node = nil
    engine = nil
    queued = 0
  }

  private func startMeterTimer() {
    guard meterTimer == nil else { return }
    let timer = Timer(timeInterval: 0.033, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, self.wanted, let node = self.node, node.isPlaying else { return }
        let sampleTime: Int64 = {
          guard let rendered = node.lastRenderTime,
                let played = node.playerTime(forNodeTime: rendered),
                played.sampleRate > 0 else { return 0 }
          return max(0, played.sampleTime)
        }()
        var targetBands: [Float] = [0, 0, 0, 0]
        var targetRMS: Float = 0
        for slice in self.meterSlices {
          if sampleTime >= slice.startSample && sampleTime < slice.endSample {
            targetBands = slice.bands
            targetRMS = slice.rms
            break
          }
          if slice.startSample <= sampleTime {
            targetBands = slice.bands
            targetRMS = slice.rms
          }
        }
        let smoothed = self.meterSmoother.step(targetBands: targetBands, targetRMS: targetRMS, dt: 0.033)
        self.meter.update(bands: smoothed.bands, rms: smoothed.rms, peak: Double(smoothed.rms))
        if self.meterSlices.count > 96 {
          self.meterSlices.removeFirst(self.meterSlices.count - 96)
        }
      }
    }
    meterTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  private func publish(_ playing: Bool) {
    #if DEBUG && targetEnvironment(simulator)
    if CommandLine.arguments.contains("--qa-island") { return }
    #endif
    guard playing || hasPublished else { return }
    hasPublished = true
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: song?.title ?? "Mac audio",
      MPMediaItemPropertyArtist: song.map { $0.album.isEmpty ? "Mac Library" : $0.album } ?? "AEQ Stream",
      MPNowPlayingInfoPropertyIsLiveStream: song == nil,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
    ]
    info[MPMediaItemPropertyArtwork] = PlaybackArtwork.sleeve(song?.title ?? "AEQ Stream")
    if canSeek {
      info[MPMediaItemPropertyPlaybackDuration] = songDuration
      info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }

  func play() {
    guard !wanted, let pair else { return }
    ownsPlayback = true
    librarySession?.cancelStart()
    let previous = libraryPlayer.flatMap { librarySession?.yield($0) ?? $0.yieldToStream() }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    interruption.cancel()
    wanted = true
    message = "Connecting"
    target = 0.6
    task = Task {
      await previous?.drained()
      guard !Task.isCancelled else { return }
      #if DEBUG && targetEnvironment(simulator)
      let flags = CommandLine.arguments
      if flags.contains("--qa-switch") || flags.contains("--qa-island") || flags.contains("--qa-live") ||
          (flags.contains("--qa-control") && !flags.contains("--qa-safety")) {
        if flags.contains("--qa-switch") { precondition(libraryPlayer?.playback.isPlaying == false) }
        message = "Live"
        return
      }
      #endif
      refresh()
      let path = song.map { "song/" + $0.id.uuidString } ?? "audio"
      var after: Int? = song == nil ? nil : playedBlocks
      var delay = 1
      var refreshed = ProcessInfo.processInfo.systemUptime
      while !Task.isCancelled {
        do {
          let start = ProcessInfo.processInfo.systemUptime
          let (data, response) = try await request(path, pair, after: after)
          if !dataSaver && response.mimeType != LosslessAudio.contentType {
            throw Failure.losslessUnavailable
          }
          let decoded = await Task.detached(priority: .userInitiated) {
            StreamPacket(data, response: response)
          }.value
          try Task.checkCancellation()
          guard let packet = decoded else { throw Failure.offline }
          if receivedAAC != (response.mimeType == "audio/aac") { receivedAAC = response.mimeType == "audio/aac" }
          if let after, packet.sequence != after + 1 { reset() }
          if delay > 1 {
            refresh()
            if node?.isPlaying == true {
              message = "Live"
              publish(true)
            }
          }
          after = packet.sequence
          latency = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
          if start - refreshed > 4 {
            refresh()
            refreshed = start
          }
          if song != nil, let raw = response.value(forHTTPHeaderField: "X-Duration"),
            let seconds = Double(raw), seconds.isFinite, (0...864000).contains(seconds)
          {
            blockDuration = Double(packet.buffer.frameLength) / packet.buffer.format.sampleRate
            if songRate != packet.buffer.format.sampleRate { songRate = packet.buffer.format.sampleRate }
            if songDuration != seconds { songDuration = seconds }
          }
          let last = song != nil && response.value(forHTTPHeaderField: "X-End") == "1"
          do { try schedule(packet.buffer, block: song == nil ? nil : packet.sequence, last: last) } catch {
            pause()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            message = "Check your audio output and tap Play"
            return
          }
          if last { return }
          delay = 1
          while queued > 1.25 {
            guard engine?.isRunning == true else { throw Failure.offline }
            try await Task.sleep(for: .milliseconds(50))
          }
        } catch {
          if Task.isCancelled { return }
          if (error as? Failure) == .unauthorized {
            pause()
            needsPair = true
            state = nil
            controlError = "Pairing expired"
            message = "Pair again"
            return
          }
          if (error as? Failure) == .missing {
            pause()
            message = "Refresh the Mac library"
            return
          }
          if (error as? Failure) == .losslessUnavailable {
            pause()
            message = "Update Mac AEQ for lossless audio"
            return
          }
          if (error as? Failure) == .unsupported {
            pause()
            message = song == nil ? "Use 192 kHz or less on Mac" : "Unavailable audio format"
            return
          }
          // Preserve queued sound and the engine during transient network changes.
          if delay == 1, engine?.isRunning == true {
            message = "Reconnecting"
            delay = 2
            try? await Task.sleep(for: .milliseconds(100))
            continue
          }
          if engine?.isRunning != true { reset() }
          publish(false)
          state = nil
          refresh()
          if song == nil { after = nil } else if engine == nil { after = playedBlocks }
          message = "Reconnecting"
          target = min(1.0, target + 0.15)
          try? await Task.sleep(for: .seconds(delay))
          delay = min(6, delay * 2)
        }
      }
    }
  }

  #if DEBUG && targetEnvironment(simulator)
    func demoSong() {
      song = LibrarySong(id: UUID(), title: "Midnight Horizon", album: "AEQ Studio")
      songDuration = 222
      playedBlocks = 336
    }

    // Exercise the real interruption observers and 401 handling without starting an audio device.
    func checkSafety(_ fixture: Pair) async {
      // Exercise both real network decoders on iOS, without opening an output.
      pair = fixture
      guard let first = try? await library().first else { preconditionFailure("Missing QA song") }
      for lossy in [false, true] {
        dataSaver = lossy
        guard let (bytes, response) = try? await request("song/" + first.id.uuidString, fixture, after: 0),
          response.mimeType == (lossy ? "audio/aac" : LosslessAudio.contentType),
          let block = StreamPacket(bytes, response: response),
          block.buffer.frameLength == 12000, let stereo = block.buffer.floatChannelData,
          abs(stereo[0][1000]) > 0.001, abs(stereo[1][1000]) > 0.001
        else { preconditionFailure("iPhone audio loopback failed") }
      }
      dataSaver = false
      wanted = true
      NotificationCenter.default.post(
        name: AVAudioSession.routeChangeNotification, object: session,
        userInfo: [
          AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable
            .rawValue
        ])
      try? await Task.sleep(for: .milliseconds(200))
      precondition(!wanted && message == "Output disconnected")
      var invalid = fixture
      invalid.token = String(repeating: "0", count: 64)
      pair = invalid
      play()
      for _ in 0..<80 where wanted { try? await Task.sleep(for: .milliseconds(50)) }
      precondition(!wanted && needsPair && state == nil && message == "Pair again")
      // The fixture keeps its system-audio endpoint offline until this
      // receiver observes the outage. Only the normal automatic retry may
      // obtain the next post-DSP packets. The sink below never opens an output.
      pair = fixture
      needsPair = false
      play()
      for _ in 0..<100 where message != "Reconnecting" { try? await Task.sleep(for: .milliseconds(50)) }
      precondition(wanted && message == "Reconnecting")
      let marker = FileManager.default.temporaryDirectory.appendingPathComponent("aeq-qa-reconnecting")
      try! Data("ready".utf8).write(to: marker, options: .atomic)
      for _ in 0..<120 where wanted { try? await Task.sleep(for: .milliseconds(50)) }
      precondition(!wanted && message == "Recovered")
      // Report all completed assertions through the isolated test container.
      let proof = FileManager.default.temporaryDirectory.appendingPathComponent("aeq-qa-safety")
      try! Data("verified".utf8).write(to: proof, options: .atomic)
    }
  #endif

  private func schedule(_ buffer: AVAudioPCMBuffer, block: Int?, last: Bool) throws {
    let format = buffer.format
    let rate = format.sampleRate
    #if DEBUG && targetEnvironment(simulator)
    if CommandLine.arguments.contains("--qa-safety") {
      guard rate == 48000, buffer.frameLength == 12288, let channels = buffer.floatChannelData,
            abs(channels[0][1000]) > 0.001, abs(channels[1][1000]) > 0.001
      else { preconditionFailure("Missing post-DSP audio after reconnect") }
      queued += Double(buffer.frameLength) / rate
      if queued >= target {
        pause()
        message = "Recovered"
      }
      return
    }
    #endif
    if engine?.isRunning != true || node?.outputFormat(forBus: 0).sampleRate != rate {
      reset()
      try session.setCategory(.playback, mode: .default)
      try session.setActive(true)
      let audio = AVAudioEngine()
      let source = AVAudioPlayerNode()
      audio.attach(source)
      audio.connect(source, to: audio.mainMixerNode, format: format)
      try audio.start()
      engine = audio
      node = source
    }
    let duration = Double(buffer.frameLength) / rate
    queued += duration
    // Slice the scheduled buffer into ~33 ms audio-reactive meter entries aligned to player sampleTime.
    if meterAnalyzer == nil || meterRate != rate {
      meterAnalyzer = AudioBandAnalyzer(sampleRate: rate)
      meterRate = rate
    }
    if let channels = buffer.floatChannelData, buffer.frameLength > 0 {
      let left = channels[0]
      let right = channels[format.channelCount >= 2 ? 1 : 0]
      let total = Int(buffer.frameLength)
      let step = max(1, Int(rate * 0.033))
      var offset = 0
      while offset < total {
        let count = min(step, total - offset)
        if let result = meterAnalyzer?.analyze(left: left, right: right, offset: offset, count: count) {
          let b = result.bands
          let start = scheduledFrames + Int64(offset)
          meterSlices.append(MeterSlice(startSample: start, endSample: start + Int64(count),
                                        bands: [b.0, b.1, b.2, b.3], rms: result.rms))
        }
        offset += count
      }
      scheduledFrames += Int64(total)
      if meterSlices.count > 128 {
        meterSlices.removeFirst(meterSlices.count - 128)
      }
    }
    let id = epoch
    node?.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.epoch == id else { return }
        if let block { self.playedBlocks = max(self.playedBlocks, block) }
        if last {
          self.pause()
          self.playedBlocks = 0
          self.message = "Finished"
          return
        }
        self.queued = max(0, self.queued - duration)
        if self.queued < 0.01 {
          self.node?.pause()
          self.meterTimer?.invalidate()
          self.meterTimer = nil
          self.meterSmoother.reset()
          self.meter.reset()
          self.target = min(1.0, self.target + 0.15)
          self.message = "Buffering"
          self.publish(false)
        }
      }
    }
    if node?.isPlaying != true {
      message = "Buffering"
      if last || queued >= target {
        node?.play()
        startMeterTimer()
        publish(true)
        message = "Live"
      }
    }
  }
}
