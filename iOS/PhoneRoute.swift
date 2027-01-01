import AVFoundation
import MediaPlayer
import Combine
import Foundation

extension PhoneRoute {
    static func current() -> PhoneRoute {
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return PhoneRoute(identity: "unavailable", label: "No output", wired: false)
        }
        let name = port.portName.isEmpty ? "System output" : port.portName
        return PhoneRoute(identity: port.portType.rawValue + "|" + port.uid,
                          label: name, wired: port.portType == .headphones)
    }
}

extension PhoneInterruption {
    mutating func resumeIfAllowed(_ event: Notification) -> Bool {
        let options = AVAudioSession.InterruptionOptions(
            rawValue: event.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        let port = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType
        return resume(on: .current(), allowed: options.contains(.shouldResume),
                      external: port != nil && port != .builtInSpeaker && port != .builtInReceiver)
    }
}
