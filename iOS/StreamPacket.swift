import AVFoundation

/// Decode one independent AAC-LC or lossless Float32 block. No audio device is opened by the decoder.
struct StreamPacket {
  let sequence: Int
  let buffer: AVAudioPCMBuffer

  init?(_ data: Data, response: HTTPURLResponse) {
    guard let sequence = Int(response.value(forHTTPHeaderField: "X-Sequence") ?? ""),
      sequence > 0, sequence < Int.max,
      let hz = Int(response.value(forHTTPHeaderField: "X-Rate") ?? ""),
      (8000...192000).contains(hz) else { return nil }
    if response.mimeType == "audio/aac" {
      guard let frames = Int(response.value(forHTTPHeaderField: "X-Frames") ?? ""),
            let trim = Int(response.value(forHTTPHeaderField: "X-Trim") ?? ""),
            let decoded = AACBlock(data: data, frames: frames, trim: trim).decode(rate: hz)
      else { return nil }
      self.sequence = sequence
      self.buffer = decoded
      return
    }
    guard response.mimeType == LosslessAudio.contentType,
      let buffer = LosslessAudio.decode(data, rate: hz)
    else { return nil }
    self.sequence = sequence
    self.buffer = buffer
  }
}
