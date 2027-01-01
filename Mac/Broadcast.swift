import Network
import SystemConfiguration
import SwiftUI

// Control and connections live on main. Only this serial queue drains the C ring.
private final class Packetizer {
  static let queue = DispatchQueue(label: "AEQ.StreamEncoder", qos: .userInitiated)
  var samples = [Float](repeating: 0, count: 1024)
  var rate: UInt32 = 0
  var pcm: [Float] = []
  func drain(_ generation: UInt32, emit: (StreamAudio, UInt32) -> Void) {
    for _ in 0..<128 {
      var hz: UInt32 = 0
      let count = stream_pop(&samples, &hz, generation)
      if count == 0 { break }
      if rate != hz {
        pcm.removeAll()
        rate = hz
      }
      pcm.append(contentsOf: samples.prefix(Int(count) * 2))
      if pcm.count * 2 >= Int(rate) {  // 250 ms, two samples per stereo frame
        emit(StreamAudio(samples: pcm, rate: Int(rate)), rate)
        pcm.removeAll(keepingCapacity: true)
      }
    }
  }
}

final class Broadcast: ObservableObject {
  static let port: UInt16 = 47831
  @Published private(set) var running = false
  @Published private(set) var muted = false
  @Published private(set) var error: String?
  private(set) var lan = false
  private(set) var token = ""
  @Published var tunnelUrl = "" {
    didSet { if oldValue != tunnelUrl { model?.broadcastChanged() } }
  }

  static func validTunnel(_ address: String) -> Bool {
    guard address.utf8.count <= 2048,
          let url = URL(string: address, encodingInvalidCharacters: false),
          url.scheme == "https", let host = url.host, !host.isEmpty,
          url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
          (1...65535).contains(url.port ?? 443) else { return false }
    return true
  }

  var normalizedTunnel: String {
    let address = tunnelUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    return Self.validTunnel(address) ? address : ""
  }

  var pairingLink: String? {
    guard running else { return nil }
    var address = tunnelUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    if address.isEmpty, lan, let host = SCDynamicStoreCopyLocalHostName(nil) as String? {
        address = "http://\(host.replacingOccurrences(of: " ", with: "-")).local:\(Broadcast.port)"
    }
    guard let url = URL(string: address), let host = url.host, !host.isEmpty,
          url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
          Self.validTunnel(address) || (lan && url.scheme == "http" && host.lowercased().hasSuffix(".local"))
    else { return nil }
    var link = URLComponents()
    link.scheme = "aeq"
    link.host = "pair"
    link.queryItems = [.init(name: "url", value: address), .init(name: "token", value: token)]
    return link.string
  }

  @Published private(set) var libraryStatus = ""
  private var folder: MusicFolder?
  private var scan: Task<Void, Never>?
  private var songs: [LibrarySong] = []
  private var listener: NWListener?
  var enabled: Bool { listener != nil }
  var boundPort: UInt16? { listener?.port?.rawValue }
  private var pending: [NWConnection] = []
  private weak var model: AudioModel?
  private var peers = [NWConnection]()
  private var clock: DispatchSourceTimer?
  private var generation: UInt32 = 0
  private var sequence = 0
  private var packets: [(id: Int, rate: UInt32, audio: StreamAudio, time: TimeInterval)] = []

  func start(model: AudioModel, lan: Bool, port: UInt16 = Broadcast.port, initialMute: Bool? = nil) throws {
    if listener != nil { throw ControlError("Stop sharing before restarting.") }
    let parameters = NWParameters.tcp
    if !lan {
      parameters.requiredLocalEndpoint = .hostPort(
        host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
    }
    let server = try NWListener(
      using: parameters, on: lan ? NWEndpoint.Port(rawValue: port)! : .any)
    if lan { server.service = .init(name: "AEQ", type: "_aeq._tcp") }
    self.model = model
    self.lan = lan
    error = nil
    token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    listener = server
    server.stateUpdateHandler = { [weak self, weak server] state in
      guard let self, let server, self.listener === server else { return }
      switch state {
      case .ready:
        if let initialMute { self.muted = initialMute }
        self.running = true
        self.model?.broadcastChanged()
        self.beginEncoding()
      case .failed, .waiting:
        self.stop(preserveMute: true)
        self.model?.broadcastChanged()
        self.error = "Stream unavailable. Check port and network permission."
      default: break
      }
    }
    server.newConnectionHandler = { [weak self, weak server] connection in
      guard let self, let server, self.listener === server, self.peers.count < 24 else {
        connection.cancel()
        return
      }
      if self.pending.count >= 8 { self.close(self.pending[0]) }
      self.pending.append(connection)
      self.peers.append(connection)
      connection.start(queue: .main)
      self.receive(connection, Data())
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
        if let connection { self?.close(connection) }
      }
    }
    server.start(queue: .main)
  }

  private func beginEncoding() {
    generation = generation % 0x7fff_ffff + 1
    let timer = DispatchSource.makeTimerSource(queue: Packetizer.queue)
    let encoder = Packetizer()
    let id = generation
    stream_mode(id, muted)
    timer.schedule(deadline: .now(), repeating: .milliseconds(16))
    timer.setEventHandler { [weak self] in
      encoder.drain(id) { audio, rate in
        DispatchQueue.main.async { [weak self] in
          guard let self, self.running, self.generation == id else { return }
          self.sequence += 1
          self.packets.append((self.sequence, rate, audio, ProcessInfo.processInfo.systemUptime))
          if self.packets.count > 5 { self.packets.removeFirst() }
        }
      }
    }
    clock = timer
    timer.resume()
  }

  func flush() {
    guard running else { return }
    clock?.cancel()
    packets.removeAll()
    beginEncoding()
  }

  func mute(_ value: Bool) {
    muted = value
    stream_mode(running ? generation : 0, value)
  }

  func shareMusic(_ url: URL?) {
    scan?.cancel()
    scan = nil
    folder = nil
    songs.removeAll()
    libraryStatus = ""
    guard running, let url else { return }
    let source = MusicFolder(url)
    folder = source
    libraryStatus = "Reading folder…"
    scan = Task { @MainActor [weak self] in
      do {
        let listing = try await source.scan()
        guard let self, self.folder === source else { return }
        self.songs = listing
        self.libraryStatus = "\(listing.count) songs · \(url.lastPathComponent)"
      } catch {
        if self?.folder === source { self?.libraryStatus = "Couldn’t read this folder" }
      }
    }
  }

  func stop(preserveMute: Bool = false) {
    shareMusic(nil)
    muted = preserveMute && muted
    stream_mode(0, muted)
    clock?.cancel()
    clock = nil
    listener?.cancel()
    listener = nil
    for peer in peers { peer.cancel() }
    peers.removeAll()
    packets.removeAll()
    running = false
    pending.removeAll()
    token = ""
    lan = false
  }

  private func close(_ peer: NWConnection) {
    pending.removeAll { $0 === peer }
    peers.removeAll { $0 === peer }
    peer.cancel()
  }

  private func replyAudio(_ peer: NWConnection, _ audio: StreamAudio,
                          _ preference: StreamAudio.Preference, metadata: String) {
    if preference == .aac, let aac = audio.aac {
      let trim = "X-Frames: \(aac.frames)\r\nX-Trim: \(aac.trim)\r\n"
      reply(peer, 200, aac.data, extra: metadata + trim, type: "audio/aac")
    } else {
      let bytes = preference == .mesh ? audio.modern ?? audio.standard : audio.standard
      reply(peer, 200, bytes, extra: metadata, type: LosslessAudio.contentType)
    }
  }

  private func reply(_ peer: NWConnection, _ code: Int, _ data: Data = Data(),
                     extra: String = "", type: String = "application/json") {
    let header =
      "HTTP/1.1 \(code) AEQ\r\nCache-Control: no-store, private\r\nConnection: close\r\nContent-Type: \(type)\r\n\(extra)Content-Length: \(data.count)\r\n\r\n"
    peer.send(
      content: Data(header.utf8) + data,
      completion: .contentProcessed { [weak self] _ in self?.close(peer) })
  }

  private func receive(_ peer: NWConnection, _ prefix: Data) {
    peer.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
      [weak self] bytes, _, end, err in
      guard let self, self.peers.contains(where: { $0 === peer }) else { return }
      guard let bytes, err == nil, prefix.count + bytes.count <= 16384 else {
        self.close(peer)
        return
      }
      let request = prefix + bytes
      guard let split = request.range(of: Data("\r\n\r\n".utf8)) else {
        if !end { self.receive(peer, request) } else { self.close(peer) }
        return
      }
      let lines = String(decoding: request[..<split.lowerBound], as: UTF8.self).components(
        separatedBy: "\r\n")
      var headers = [String: String]()
      for line in lines.dropFirst() {
        let parts = line.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, headers[parts[0].lowercased()] == nil else {
          self.reply(peer, 400)
          return
        }
        headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
      }
      guard self.running, !self.token.isEmpty, headers["authorization"] == "Bearer " + self.token
      else {
        self.reply(peer, 401)
        return
      }
      self.pending.removeAll { $0 === peer }
      let body = request[split.upperBound...]
      guard headers["transfer-encoding"] == nil, let size = Int(headers["content-length"] ?? "0"),
        size >= body.count, size <= 4096
      else {
        self.reply(peer, 400)
        return
      }
      if body.count < size {
        if !end { self.receive(peer, request) } else { self.close(peer) }
        return
      }
      let path = lines[0].split(separator: " ").prefix(2).joined(separator: " ")
      self.route(peer, path: path, headers: headers, body: body)
    }
  }

  private func route(_ peer: NWConnection, path: String, headers: [String: String], body: Data) {
    guard let model = self.model else {
      self.reply(peer, 503)
      return
    }
    do {
      let preference = StreamAudio.Preference(headers: headers)
      let command: LocalCommand
      switch path {
      case "GET /library":
        reply(peer, 200, try JSONEncoder().encode(songs))
        return
      case let path where path.hasPrefix("GET /track/"):
        guard let source = folder, let id = UUID(uuidString: String(path.dropFirst(11))) else {
          reply(peer, 404)
          return
        }
        Task { @MainActor [weak self] in
          guard let self else { return }
          do {
            let info = try await source.metadata(id)
            guard self.peers.contains(where: { $0 === peer }) else { return }
            guard self.folder === source else { self.reply(peer, 404); return }
            self.reply(peer, 200, try JSONEncoder().encode(info))
          } catch MusicFolder.Failure.unavailable { self.reply(peer, 404) }
            catch { self.reply(peer, 422) }
        }
        return
      case let path where path.hasPrefix("GET /song/"):
        guard let source = folder, let id = UUID(uuidString: String(path.dropFirst(10))),
              let after = Int(headers["x-after"] ?? "0") else { reply(peer, 404); return }
        let tone = model.tone
        let bypass = model.bypass
        Task { @MainActor [weak self] in
          guard let self else { return }
          do {
            let packet = try await source.read(id, after: after, tone: tone, bypass: bypass)
            guard self.peers.contains(where: { $0 === peer }) else { return }
            guard self.folder === source else { self.reply(peer, 404); return }
            let metadata = "X-Sequence: \(after + 1)\r\nX-Rate: \(packet.rate)\r\nX-End: \(packet.last ? 1 : 0)\r\n"
              + "X-Duration: \(packet.duration)\r\n"
            self.replyAudio(peer, packet.audio, preference, metadata: metadata)
          } catch MusicFolder.Failure.unavailable { self.reply(peer, 404) }
            catch { self.reply(peer, 422) }
        }
        return
      case "GET /audio":
        self.audio(peer, after: Int(headers["x-after"] ?? "") ?? -1, preference: preference)
        return
      case "GET /status":
        command = LocalCommand(op: "status", revision: nil, expires: 0, patch: nil, original: nil)
      case "POST /control":
        command = try JSONDecoder().decode(LocalCommand.self, from: body)
        let ttl = command.expires - Date().timeIntervalSince1970
        guard ttl > 0, ttl <= 10,
          ["preview", "compare", "mute"].contains(command.op)
        else {
          self.reply(peer, 403)
          return
        }
      default:
        self.reply(peer, 404)
        return
      }
      var state = try model.handle(command, local: false)
      state.profiles = Dictionary(uniqueKeysWithValues: Reference.allCases.map {
        ($0.rawValue, model.profile($0))
      })
      self.reply(peer, 200, try JSONEncoder().encode(state))
    } catch { self.reply(peer, 409) }
  }

  private func audio(_ peer: NWConnection, after: Int, preference: StreamAudio.Preference) {
    guard peers.contains(where: { $0 === peer }) else { return }
    guard model?.playing == true else {
      reply(peer, 503)
      return
    }
    guard let rate = model?.rate, (8000...192000).contains(rate) else {
      reply(peer, 422)
      return
    }
    let packet = after < 0 ? packets.last : packets.first { $0.id > after }
    if let packet, ProcessInfo.processInfo.systemUptime - packet.time < 1.4 {
      replyAudio(peer, packet.audio, preference, metadata: "X-Sequence: \(packet.id)\r\nX-Rate: \(packet.rate)\r\n")
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
        self?.audio(peer, after: after, preference: preference)
      }
    }
  }
}
