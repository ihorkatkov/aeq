import Foundation
import CoreAudio

/// The built-in 3.5 mm socket identifies a port, not the headset model.
/// Use the UID for discrete devices and split built-in speakers from analog
/// headphones even on hardware that changes data sources on a single device.
struct AudioRoute: Equatable {
    let id: AudioDeviceID
    let key: String
    let title: String
    let rate: Double
    let headphones: Bool

    var bluetooth = false

    static func current() -> AudioRoute? {
        guard let id = number(AudioObjectID(kAudioObjectSystemObject),
                              kAudioHardwarePropertyDefaultOutputDevice), id != 0,
              let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
        let title = string(id, kAudioObjectPropertyName) ?? "Audio output"
        let source = number(id, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)
        let transport = number(id, kAudioDevicePropertyTransportType)
        let builtIn = transport == kAudioDeviceTransportTypeBuiltIn
        let isJack = builtIn && (source == 0x6864706E ||
            uid.lowercased().contains("headphone") ||
            title.localizedCaseInsensitiveContains("headphone"))
        let key = builtIn ? (isJack ? "builtin.jack" : "builtin.\(uid).\(source ?? 0)") : uid
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var sampleRate: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        if AudioObjectGetPropertyData(id, &address, 0, nil, &size, &sampleRate) != noErr ||
            !sampleRate.isFinite || sampleRate < 1 { sampleRate = 0 }
        return AudioRoute(id: id, key: key, title: title, rate: sampleRate.rounded(), headphones: isJack,
                          bluetooth: transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE)
    }

    private static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(id, &address),
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let result = value?.takeRetainedValue() else { return nil }
        return result as String
    }
}

/// All state changes are serialized by the main run loop. A lightweight poll
/// in AudioModel also catches drivers that do not send a data-source event.
final class RouteListener {
    private var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private let block: AudioObjectPropertyListenerBlock

    init(_ changed: @escaping () -> Void) {
        block = { _, _ in changed() }
        _ = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                &address, .main, block)
    }
    deinit {
        _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                   &address, .main, block)
    }
}
