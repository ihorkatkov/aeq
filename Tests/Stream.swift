import AVFoundation
import CoreImage.CIFilterBuiltins
import Foundation

private final class Fixture: AudioStream {
  let dsp = pa_create(48000)!
  deinit { pa_destroy(dsp) }
  func start(route: AudioRoute, intent: Progress, tone: Tone, bypass: Bool) throws -> Double {
    apply(tone, bypass: bypass)
    return 48000
  }
  func stop() throws {}
  func peak() throws -> Double { 0.1 }
  func apply(_ tone: Tone, bypass: Bool) { tone.apply(dsp, bypass: bypass) }
  func produce(muted: Bool, firstFrame: Int = 0, batches: Int = 24) -> [Float] {
    var expected: [Float] = []
    for batch in 0..<batches {
      var samples: [Float] = []
      for frame in 0..<512 {
        let t = Double(firstFrame + batch * 512 + frame) * 2 * Double.pi / 48000
        samples.append(Float(0.2 * sin(440 * t)))
        samples.append(Float(0.15 * sin(880 * t)))
      }
      pa_process(dsp, &samples, 512)
      precondition(stream_push(samples, 512, 48000) == muted)
      expected += samples
    }
    return expected
  }
}

@main enum Loopback {
  @MainActor static func main() async throws {
    let home = URL(fileURLWithPath: ".build/Check/" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let fixture = Fixture()
    let route = AudioRoute(id: 42, key: "test", title: "Synthetic", rate: 48000, headphones: true)
    let model = AudioModel(stream: fixture, current: { route }, inbox: LocalInbox(home: home), broadcastPort: 0)
    defer { model.shutdown() }
    let originalRevision = model.revision
    model.togglePower()
    precondition(originalRevision != model.revision)
    let server = model.broadcast
    try server.start(model: model, lan: false, port: 0)
    for _ in 0..<240 where !server.running || !model.playing {
      try await Task.sleep(for: .milliseconds(25))
    }
    guard server.running,model.playing,var port = server.boundPort else { throw ControlError(server.error ?? "Test capture or listener not ready.") }
    if CommandLine.arguments.count == 1 {
      let other = AudioModel(stream: Fixture(), current: { route },
                             inbox: LocalInbox(home: home.appendingPathComponent("conflict")),
                             broadcastPort: port)
      defer { other.shutdown() }
      other.togglePower()
      for _ in 0..<120 where !other.playing { try await Task.sleep(for: .milliseconds(10)) }
      precondition(other.playing)
      var conflict: Reply?
      try other.serviceControl(LocalCommand(op: "stream", revision: other.revision,
                                            expires: Date().timeIntervalSince1970 + 4, patch: nil,
                                            original: nil, enabled: true, mute: true)) { conflict = $0 }
      for _ in 0..<120 where conflict == nil { try await Task.sleep(for: .milliseconds(10)) }
      precondition(conflict?.error != nil && conflict?.state == nil)
      precondition(!other.broadcast.enabled && !other.broadcast.muted && other.broadcast.error != nil)
    }
    let token = server.token
    precondition(token.count == 64)
    let music = home.appendingPathComponent("Music", isDirectory: true)
    let album = music.appendingPathComponent("Test Album", isDirectory: true)
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
    func writeSong(_ title: String) throws {
      let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
      var settings = format.settings
      settings[AVLinearPCMIsNonInterleaved] = false
      let file = try AVAudioFile(forWriting: album.appendingPathComponent(title + ".wav"),
                                 settings: settings)
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 19000)!
      buffer.frameLength = 19000
      for i in 0..<19000 {
        buffer.floatChannelData![0][i] = Float(0.16 * sin(Double(i) * 0.06))
        buffer.floatChannelData![1][i] = Float(0.11 * sin(Double(i) * 0.12))
      }
      let repeats = CommandLine.arguments.count == 3 ? 114 : 1
      for _ in 0..<repeats { try file.write(from: buffer) }
    }
    try writeSong("Left and Right")
    try writeSong("Stereo Sweep")
    try FileManager.default.createSymbolicLink(at: music.appendingPathComponent("Alias.wav"),
      withDestinationURL: album.appendingPathComponent("Left and Right.wav"))
    server.shareMusic(music)
    for _ in 0..<100 where server.libraryStatus == "Reading folder…" {
      try await Task.sleep(for: .milliseconds(50))
    }
    // An isolated Simulator can drive this synthetic server over actual HTTP.
    // Send credentials through a private, one-use named pipe, never command arguments.
    if CommandLine.arguments.count == 3
      && ["--sim-control", "--sim-safety", "--sim-island"].contains(CommandLine.arguments[1])
    {
      let pipe = CommandLine.arguments[2]
      let safety = CommandLine.arguments[1] == "--sim-safety"
      if safety { model.togglePower() } // The first GET /audio must see HTTP 503.
      var info = stat()
      precondition(
        lstat(pipe, &info) == 0 && (info.st_mode & S_IFMT) == S_IFIFO && info.st_uid == getuid()
          && (info.st_mode & 0o077) == 0)
      var descriptor: Int32 = -1
      for _ in 0..<120 {
        descriptor = open(pipe, O_WRONLY | O_NONBLOCK | O_NOFOLLOW)
        if descriptor >= 0 { break }
        try await Task.sleep(for: .milliseconds(250))
      }
      guard descriptor >= 0 else { throw ControlError("Simulator did not open the QA channel.") }
      let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      try output.write(
        contentsOf: JSONSerialization.data(withJSONObject: [
          "url": "http://127.0.0.1:\(port)", "token": token,
        ]))
      try output.close()
      if safety {
        let marker = URL(fileURLWithPath: pipe).deletingLastPathComponent()
          .appendingPathComponent("aeq-qa-reconnecting")
        for _ in 0..<120 where !FileManager.default.fileExists(atPath: marker.path) {
          try await Task.sleep(for: .milliseconds(100))
        }
        guard FileManager.default.fileExists(atPath: marker.path), !model.playing else {
          throw ControlError("Receiver did not enter the reconnect state.")
        }
        model.togglePower()
        for _ in 0..<120 where !model.playing { try await Task.sleep(for: .milliseconds(25)) }
        guard model.playing else { throw ControlError("Test source did not resume.") }
        for _ in 0..<14 {
          _ = fixture.produce(muted: false)
          try await Task.sleep(for: .milliseconds(256))
        }
        print("PASS synthetic Mac capture resumed after iOS observed the outage")
        return
      }
      if CommandLine.arguments[1] == "--sim-island" {
        for preset in [Reference.clarity, .deep, .airpods, .sony, .flat, .sony, .flat] {
          for _ in 0..<250 where model.tone.preset != preset {
            try await Task.sleep(for: .milliseconds(100))
          }
          guard model.tone.preset == preset else {
            throw ControlError("Expected Island preset \(preset.fullName), got \(model.tone.preset.fullName).")
          }
          // The UI test advances only when this server has seen the requested
          // profile. A redirected stdout stream may otherwise stay buffered.
          let confirmation = "PASS authenticated Island preset \(preset.fullName)\n"
          try FileHandle.standardOutput.write(contentsOf: Data(confirmation.utf8))
        }
        try await Task.sleep(for: .seconds(3))
        return
      }
      var edited: Tone?
      var switched = false
      var heard = Set<Double>()
      for _ in 0..<1500 {
        if model.tone.preset == .deep && model.tone.bass > 0.1 && !switched {
          edited = model.tone
          heard.insert(model.tone.bass)
        }
        if let edited {
          if model.tone.preset == .sony { switched = true }
          if switched && model.tone == edited {
            guard server.muted else { throw ControlError("Mac output was not muted by the iPhone.") }
            precondition(heard.count > 1)
            print("PASS authenticated Mac speaker mute from the live player")
            print("PASS streamed intermediate bass adjustments: \(heard.count) positive levels")
            print("PASS Simulator HTTP controls confirmed by Mac: Deep, bass \(edited.bass) dB, Save and recall after Sony WH")
            try await Task.sleep(for: .seconds(4))
            return
          }
        }
        try await Task.sleep(for: .milliseconds(100))
      }
      throw ControlError("Expected Simulator edits did not arrive.")
    }
    let link = "aeq://pair?url=https://studio.example.org/path&token=" + token
    let pair = Pair(link, key: "")
    precondition(pair?.url.host == "studio.example.org" && pair?.token == token)
    func qrImage(_ payload: String) -> Data {
      let qr = CIFilter.qrCodeGenerator()
      qr.message = Data(payload.utf8)
      let image = qr.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
      let space = CGColorSpaceCreateDeviceRGB()
      return CIContext().pngRepresentation(of: image, format: .RGBA8, colorSpace: space)!
    }
    precondition(Pair.invitation(in: qrImage(link)) == link)
    precondition(Pair.invitation(in: qrImage("https://studio.example.org/")) == nil)
    precondition(Pair.invitation(in: Data()) == nil)
    print("PASS local QR import and rejection of unrelated QR or invalid images")
    precondition(Pair("http://studio.local:47831", key: token) != nil)
    for invalid in [
      "http://studio.example.org", "https://name@studio.local", "https://host/path?token=x",
      "file:///tmp",
    ] {
      precondition(Pair(invalid, key: token) == nil)
    }
    precondition(Pair("https://studio.example.org", key: "short") == nil)
    func checkBinding(_ port: UInt16) throws {
      let probe = Process()
      probe.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
      probe.arguments = [
        "-nP", "-a", "-p", String(ProcessInfo.processInfo.processIdentifier), "-iTCP:\(port)",
        "-sTCP:LISTEN", "-Fn",
      ]
      let pipe = Pipe()
      probe.standardOutput = pipe
      try probe.run()
      let binding = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      probe.waitUntilExit()
      precondition(
        binding.split(separator: "\n").filter { $0.hasPrefix("n") } == ["n127.0.0.1:\(port)"])
      print("PASS listener bound only to IPv4 loopback")
    }
    try checkBinding(port)
    var latest: HTTPURLResponse?
    func call(
      _ path: String, _ key: String?, _ status: Int, _ body: [String: Any]? = nil, after: Int? = nil,
      aac: Bool = false, mesh: Bool = false
    )
      async throws -> Data
    {
      var req = URLRequest(
        url: URL(string: "http://127.0.0.1:\(port)/" + path)!, timeoutInterval: 3)
      req.setValue((aac ? "audio/aac, " : "") + LosslessAudio.contentType, forHTTPHeaderField: "Accept")
      if mesh { req.setValue("lzmesh", forHTTPHeaderField: "X-AEQ-Compression") }
      if let after { req.setValue(String(after), forHTTPHeaderField: "X-After") }
      if let key { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
      if path == "control" {
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body ?? [:])
      }
      let (bytes, response) = try await URLSession.shared.data(for: req)
      precondition((response as? HTTPURLResponse)?.statusCode == status,
        "Expected HTTP \(status), received \((response as? HTTPURLResponse)?.statusCode ?? 0) on \(path.prefix(5))")
      latest = response as? HTTPURLResponse
      return bytes
    }
    for path in ["audio", "status", "control", "library", "track/" + UUID().uuidString, "song/" + UUID().uuidString] {
      for key in [nil, "wrong"] as [String?] {
        let denied = try await call(path, key, 401)
        precondition(denied.isEmpty)
      }
    }
    let catalog = try await call("library", token, 200)
    let entries = try JSONDecoder().decode([LibrarySong].self, from: catalog)
    precondition(entries.count == 2 && entries.first?.title == "Left and Right")
    precondition(!String(decoding: catalog, as: UTF8.self).contains(music.path))
    let track = "track/" + entries[0].id.uuidString
    let details = try await call(track, token, 200)
    let info = try JSONDecoder().decode(SongMetadata.self, from: details)
    precondition(info.valid && info.frames == 19000 && info.rate == 48000 && info.blockDuration == 0.25)
    _ = try await call("track/" + UUID().uuidString, token, 404)
    let song = "song/" + entries[0].id.uuidString
    _ = try await call("song/" + UUID().uuidString, token, 404)
    _ = try await call(song, token, 404, after: -1)
    for index in 0...1 {
      let bytes = try await call(song, token, 200, after: index)
      let packet = StreamPacket(bytes, response: latest!)!
      precondition(packet.sequence == index + 1 && packet.buffer.frameLength == 12000)
      precondition(latest!.value(forHTTPHeaderField: "X-End") == String(index))
      precondition(Double(latest!.value(forHTTPHeaderField: "X-Duration")!) == 19_000.0 / 48_000)
      let samples = packet.buffer.floatChannelData!
      precondition(abs(samples[0][1000]) > 0.001 && abs(samples[1][1000]) > 0.001)
      if index == 1 { precondition(samples[0][11999] == 0) }
      let mobile = try await call(song, token, 200, after: index, aac: true)
      precondition(latest!.mimeType == "audio/aac" && mobile.count < bytes.count / 2)
      let decoded = StreamPacket(mobile, response: latest!)!
      precondition(decoded.buffer.frameLength == 12000 && decoded.sequence == index + 1)
      precondition(abs(decoded.buffer.floatChannelData![0][1000]) > 0.001)
      if index == 1 { precondition(abs(decoded.buffer.floatChannelData![0][11999]) < 0.001) }
    }
    let seek = try await call(song, token, 200, after: 1)
    precondition(StreamPacket(seek, response: latest!)?.sequence == 2)
    _ = try await call(song, token, 404, after: 2)
    server.shareMusic(nil)
    _ = try await call(track, token, 404)
    _ = try await call(song, token, 404)
    let empty = try await call("library", token, 200)
    precondition(String(decoding: empty, as: UTF8.self) == "[]")
    print("PASS private library listing, auth, symlink exclusion, stereo stream, EOF and removal")
    for (index, base) in [Reference.flat, .clarity, .deep].enumerated() {
      let tone = Tone(preset: base, bass: 1.25, presence: -0.5, air: 0.75)
      for hz in [55.0, 120, 2600, 10000] {
        let baseline = pa_response(48000, Int32(index), 1.25, -0.5, 0.75, hz)
        precondition(tone.response(hz, rate: 48000).bitPattern == baseline.bitPattern)
      }
    }
    let sony = Tone(preset: .sony, bass: -1, presence: 0.25, air: 0.5, width: 1.1,
                    crossfeed: 0.12, space: 0.42, boost: 0.08)
    let pods = Tone(preset: .airpods, space: 0.21)
    for base in [Reference.sony, .airpods] {
      let tone = Tone(preset: base)
      precondition(tone.response(45, rate: 48000) < tone.trim(48000))
      precondition(tone.response(2600, rate: 48000) > tone.trim(48000))
    }
    for profile in [sony, pods] {
      model.edit(profile)
      model.remember(model.revision)
    }
    var replacement = sony
    replacement.bass = 4
    model.edit(replacement)
    model.remember(model.revision)
    model.undoSave(model.revision)
    precondition(model.saved == pods && model.profile(.sony) == sony && model.tone == replacement)
    for desired in [sony, pods, Tone()] {
      let data = try await call("control", token, 200, [
        "op": "preview", "revision": model.revision, "expires": Date().timeIntervalSince1970 + 4,
        "patch": ["preset": desired.preset.rawValue],
      ])
      let reply = try JSONSerialization.jsonObject(with: data) as! [String: Any]
      let profiles = reply["profiles"] as! [String: Any]
      let recalled = try JSONDecoder().decode(Tone.self, from: JSONSerialization.data(withJSONObject: profiles[desired.preset.rawValue]!))
      precondition(recalled == desired)
      let current = try JSONSerialization.data(withJSONObject: reply["current"]!)
      let actual = try JSONDecoder().decode(Tone.self, from: current)
      precondition(actual == desired && model.tone == desired)
    }
    print("PASS legacy bit-identical EQ, Sony WH and AirPods Pro response and HTTP recall")
    let initial = try await call("status", token, 200)
    var state = try JSONSerialization.jsonObject(with: initial) as! [String: Any]
    let received = try RemoteState.decode(initial)
    precondition(received.current.valid && received.profiles?.count == Reference.allCases.count)
    precondition(received.tuningRate(songRate: 44100) == 44100)
    var invalid = received
    invalid.current.bass = 7
    let invalidTone = try JSONEncoder().encode(invalid)
    precondition((try? RemoteState.decode(invalidTone)) == nil)
    invalid = received
    invalid.profiles?["airpods"] = .flat
    let invalidProfiles = try JSONEncoder().encode(invalid)
    precondition((try? RemoteState.decode(invalidProfiles)) == nil)
    print("PASS iPhone validates HTTP tuning and uses the song sample rate")
    for op in ["stream", "pairing", "enhance", "playback", "library_import", "restore", "save", "status"] {
      _ = try await call(
        "control", token, 403,
        ["op": op, "revision": state["revision"]!, "expires": Date().timeIntervalSince1970 + 4])
    }
    _ = try await call(
      "control", token, 403,
      ["op": "mute", "original": true, "revision": state["revision"]!, "expires": 0])
    _ = try await call(
      "control", token, 409,
      [
        "op": "preview", "patch": ["boost": 2], "revision": state["revision"]!,
        "expires": Date().timeIntervalSince1970 + 4,
      ])
    precondition(!server.muted && model.revision == state["revision"] as? String)
    for (op, key, value) in [
      ("preview", "patch", ["space": 0.3, "boost": 0.08] as Any), ("compare", "original", true),
      ("compare", "original", false), ("mute", "original", true),
    ] {
      let request: [String: Any] = [
        "op": op, key: value, "expires": Date().timeIntervalSince1970 + 4,
        "revision": state["revision"]!,
      ]
      let data = try await call("control", token, 200, request)
      state = try JSONSerialization.jsonObject(with: data) as! [String: Any]
      let tone = state["current"] as! [String: Any]
      precondition(tone["space"] as? Double == 0.3 && tone["boost"] as? Double == 0.08)
      if op == "compare" { precondition(state["bypass"] as? Bool == value as? Bool) }
      _ = try await call("control", token, 409, request)
    }
    precondition(server.muted)
    // Each HTTP request opens a fresh TCP connection. Drop the first client, then rejoin live.
    for n in 0...1 {
      let expected = fixture.produce(muted: true)
      try await Task.sleep(for: .milliseconds(100))
      let bytes = try await call("audio", token, 200, after: n == 0 ? nil : n, mesh: n == 1)
      precondition(latest!.mimeType == LosslessAudio.contentType && bytes.count <= 4 * expected.count + 9)
      var peak: Float = 0
      let packet = StreamPacket(bytes, response: latest!)!
      precondition(packet.sequence == n + 1 && packet.buffer.format.sampleRate == 48000)
      precondition(StreamPacket(Data(bytes.dropLast()), response: latest!) == nil)
      let channels = packet.buffer.floatChannelData!
      for i in expected.indices {
        let sample = channels[i % 2][i / 2]
        precondition(sample.bitPattern == expected[i].bitPattern)
        peak = max(peak, abs(sample))
      }
      precondition(peak > 0.02 && peak < 0.99)
      let mobile = try await call("audio", token, 200, after: n == 0 ? nil : n, aac: true)
      precondition(latest!.mimeType == "audio/aac" && mobile.count < bytes.count / 2)
      let compressed = StreamPacket(mobile, response: latest!)!
      precondition(compressed.sequence == n + 1 && compressed.buffer.frameLength == packet.buffer.frameLength)
      let stereo = compressed.buffer.floatChannelData!
      var signal = 0.0, noise = 0.0
      for i in expected.indices {
        let v = Double(stereo[i % 2][i / 2])
        let target = Double(expected[i])
        precondition(abs(v) < 0.99)
        signal += target * target
        noise += (v - target) * (v - target)
      }
      let snr = 10 * log10(signal / noise)
      precondition(snr > 32)
      precondition(StreamPacket(Data(mobile.dropLast()), response: latest!) == nil)
      var invalid = mobile
      invalid[2] = 0
      precondition(StreamPacket(invalid, response: latest!) == nil)
      print("PASS HTTP AAC-LC reconnect \(n + 1), \(mobile.count) bytes, \(Int(snr)) dB SNR")
      print("PASS HTTP lossless \(n+1), \(expected.count / 2) frames, peak \(peak), \(bytes.count) bytes, all Float32 bits identical")
    }
    // Pace the synthetic source like 512-frame callbacks. Deliberately leave
    // the HTTP client disconnected for nearly three packet intervals, while
    // the real encoder and mute continue. Verify every frame across the gap.
    let clock = ContinuousClock()
    let start = clock.now
    let source = Task { @MainActor in
      var bits = [UInt32]()
      for chunk in 0..<(16 * 24) {
        let ns = Int64(chunk + 1) * 512 * 1_000_000_000 / 48000
        try await clock.sleep(until: start + .nanoseconds(ns), tolerance: .milliseconds(1))
        let block = fixture.produce(muted: true, firstFrame: chunk * 512, batches: 1)
        bits.append(contentsOf: block.map(\.bitPattern))
      }
      return bits
    }
    defer { source.cancel() }
    var decodedBits = [UInt32]()
    for sequence in 3...18 {
      if sequence == 7 { try await Task.sleep(for: .milliseconds(720)) }
      let bytes = try await call("audio", token, 200, after: sequence - 1, mesh: true)
      let block = StreamPacket(bytes, response: latest!)!
      precondition(block.sequence == sequence && block.buffer.frameLength == 12288)
      let channels = block.buffer.floatChannelData!
      for frame in 0..<Int(block.buffer.frameLength) {
        decodedBits.append(channels[0][frame].bitPattern)
        decodedBits.append(channels[1][frame].bitPattern)
      }
      if sequence == 5 {
        print("Loopback first 768 ms decoded in \(start.duration(to: clock.now))")
      }
      if sequence == 6 || sequence == 12 {
        let original = sequence == 6
        let data = try await call("control", token, 200, [
          "op": "compare", "original": original, "revision": state["revision"]!,
          "expires": Date().timeIntervalSince1970 + 4,
        ])
        state = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(state["bypass"] as? Bool == original)
      }
    }
    let reference = try await source.value
    precondition(decodedBits.count == 393216 && decodedBits == reference)
    print("PASS 16 paced HTTP blocks, Compare and 720 ms disconnect, 393216 bit-identical samples")
    AudioFidelity.check()
    AudioFidelity.checkDataSaver()
    for rate in [44100, 48000] {
      let frames = rate / 4 + 179
      let samples = (0..<(frames * 2)).map { Float(0.35 * sin(Double($0) * 0.087)) }
      let block = AACBlock.encode(samples, rate: rate)!
      precondition(block.decode(rate: rate)?.frameLength == UInt32(frames))
      precondition(block.decode(rate: 96000) == nil)
      precondition(AACBlock(data: block.data, frames: frames, trim: Int.max).decode(rate: rate) == nil)
      precondition(AACBlock(data: block.data, frames: -1, trim: block.trim).decode(rate: rate) == nil)
      precondition(AACBlock.encode(samples, rate: 96000) == nil)
    }
    model.togglePower()
    _ = try await call("audio", token, 503)
    let off = try await call("status", token, 200)
    let offState = try JSONSerialization.jsonObject(with: off) as! [String: Any]
    let inactiveCapture = try RemoteState.decode(off)
    precondition(inactiveCapture.tuningRate(songRate: 96000) == 96000 && inactiveCapture.tuningRate(songRate: nil) == 48000)
    precondition(offState["token"] == nil && offState["importStatus"] == nil && offState["trackId"] == nil)
    precondition(offState["muted"] as? Bool == false && server.muted)
    server.stop(preserveMute: true)
    var sample: [Float] = [0.2, 0.3]
    precondition(stream_push(&sample, 1, 48000))
    precondition(server.muted && server.token.isEmpty)
    server.stop()
    precondition(!server.muted && server.token.isEmpty && !stream_push(&sample, 1, 48000))
    try server.start(model: model, lan: false, port: 0)
    for _ in 0..<240 where !server.running { try await Task.sleep(for: .milliseconds(25)) }
    precondition(server.running && server.token != token)
    port = server.boundPort!
    _ = try await call("status", token, 401)
    _ = try await call("status", server.token, 200)
    print("PASS token rotation and old-session rejection")
    func cli(_ args: [String]) async throws -> [String: Any] {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = ["python3", "-B", "Agent/aeq.py"] + args
      var env = ProcessInfo.processInfo.environment
      env["HOME"] = home.path
      process.environment = env
      let pipe = Pipe()
      process.standardOutput = pipe
      try process.run()
      while process.isRunning { try await Task.sleep(for: .milliseconds(25)) }
      precondition(process.terminationStatus == 0)
      let reply = pipe.fileHandleForReading.readDataToEndOfFile()
      return try JSONSerialization.jsonObject(with: reply) as! [String: Any]
    }
    let status = try await cli(["status"])
    precondition(status["streaming"] as? Bool == true && status["lan"] as? Bool == false)
    for profile in [sony, pods] {
      _ = try await cli(["preview", "--preset", profile.preset.rawValue, "--revision", model.revision])
      precondition(model.tone == profile)
    }
    print("PASS CLI recalls headphone-specific tone and effects on the same output")
    let stopped = try await cli(["stream", "--enabled", "off", "--revision", model.revision])
    precondition(stopped["streaming"] as? Bool == false && !server.enabled)
    let on = try await cli(["enhance", "--enabled", "on", "--revision", model.revision])
    precondition(on["enhanced"] as? Bool == true)
    for _ in 0..<120 where !model.playing { try await Task.sleep(for: .milliseconds(25)) }
    let before = Date()
    let started = try await cli(["stream", "--enabled", "on", "--revision", model.revision,
                                 "--mute", "on", "--tunnel-url", "https://stream.example.org/a+b"])
    precondition(started["streaming"] as? Bool == true && started["muted"] as? Bool == true)
    print("PASS confirmed stream start in \(Int(-before.timeIntervalSinceNow * 1000)) ms")
    try checkBinding(server.boundPort!)
    let pairing = try await cli(["pairing"])
    for value in [started, pairing] {
      guard let link = value["pairingLink"] as? String, let pair = Pair(link, key: ""),
            pair.token == server.token, value["token"] as? String == server.token,
            pair.url.absoluteString == "https://stream.example.org/a+b",
            value["libraryUrl"] as? String == LibraryLogin.loopback else { exit(42) }
    }
    let sessionToken = server.token
    let unmuted = try await cli(["stream", "--enabled", "on", "--mute", "off", "--revision", model.revision])
    precondition(unmuted["muted"] as? Bool == false && sessionToken == server.token)
    _ = try await cli(["stream", "--enabled", "on", "--mute", "on", "--revision", model.revision])
    precondition(server.muted)
    let plain = try await cli(["status"])
    precondition(plain["token"] == nil && plain["pairingLink"] == nil && plain["tunnelUrl"] == nil)
    let offReply = try await cli(["stream", "--enabled", "off", "--revision", model.revision])
    precondition(offReply["token"] == nil && !server.muted && !server.running && !stream_push(&sample, 1, 48000))
    let disabled = try await cli(["enhance", "--enabled", "off", "--revision", model.revision])
    precondition(disabled["enhanced"] as? Bool == false)
    for address in ["http://example.org", "https://example.org?x", "https://example.org"] {
      do {
        _ = try model.handle(LocalCommand(op: "stream", revision: model.revision, expires: 0,
                                         patch: nil, original: nil, enabled: true, mute: true, tunnelUrl: address))
        fatalError("Invalid address or inactive mute accepted")
      } catch is ControlError {}
      precondition(!server.enabled && !server.muted)
    }
    for expired in [true, false] {
      var pendingReply: Reply?
      try model.serviceControl(LocalCommand(op: "stream", revision: model.revision,
                                            expires: Date().timeIntervalSince1970 + (expired ? -1 : 4),
                                            patch: nil, original: nil, enabled: true)) { pendingReply = $0 }
      if !expired { try model.setBroadcast(false) }
      for _ in 0..<120 where pendingReply == nil { try await Task.sleep(for: .milliseconds(10)) }
      precondition(pendingReply?.error != nil && pendingReply?.state == nil)
      try model.setBroadcast(false)
    }
    print("PASS actual CLI status, start, loopback and stop via isolated mailbox")
    print("PASS auth, revision conflicts, Space, Boost, Compare, mute and reconnect")
  }
}
