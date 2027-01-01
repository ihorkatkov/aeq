import Foundation

private final class Store: UserDefaults {
    private var dataByKey: [String: Data] = [:]
    override func data(forKey key: String) -> Data? { dataByKey[key] }
    override func set(_ value: Any?, forKey key: String) { dataByKey[key] = value as? Data }
}

@main
enum PhoneStateTest {
    static func main() {
        var start = LibraryStartIntent()
        start.select("A", play: true)
        start.select("B", play: true)
        precondition(!start.claim("A") && start.claim("B") && !start.claim("B"))
        start.select("A", play: true)
        start.cancel()
        precondition(!start.claim("A"))
        start.select("A", play: false)
        precondition(!start.claim("A"))
        let player = PhonePlayback.opened(title: "Test", duration: 12, rate: 44100, channels: 2)
        precondition(player.loaded && !player.isPlaying && !player.isLoading && player.position == 0)
        var playback = player
        precondition(!playback.finished && !PhonePlayback().finished && playback.status == "Ready")
        playback.position = 12
        precondition(playback.finished && playback.status == "Finished")
        playback.position -= 1
        playback.message = ""
        precondition(!playback.finished && playback.status == "Paused")
        playback.isPlaying = true
        precondition(playback.status == "Playing")
        let store = Store()
        let wired = PhoneRoute(identity: "jack", label: "Headphones", wired: true)
        let speaker = PhoneRoute(identity: "speaker", label: "Speaker", wired: false)
        var interruption = PhoneInterruption()
        interruption.began(on: wired)
        precondition(!interruption.resume(on: speaker, allowed: true, external: false))
        precondition(!interruption.resume(on: wired, allowed: true, external: true))
        interruption.began(on: wired)
        precondition(!interruption.resume(on: speaker, allowed: true, external: true))
        interruption.began(on: wired)
        precondition(!interruption.resume(on: wired, allowed: false, external: true))
        interruption.began(on: wired)
        interruption.cancel()
        precondition(!interruption.resume(on: wired, allowed: true, external: true))
        interruption.began(on: wired)
        precondition(interruption.resume(on: wired, allowed: true, external: true))
        precondition(!interruption.resume(on: wired, allowed: true, external: true))
        precondition(Reference.flat.next == .clarity && Reference.clarity.next == .deep)
        precondition(Reference.deep.next == .airpods && Reference.airpods.next == .sony && Reference.sony.next == .flat)
        for profile in Reference.allCases {
            precondition(profile.next.previous == profile && profile.previous.next == profile)
            var tone = PhoneTone(preset: profile.index)
            precondition(!tone.customized && tone.activeEffects.isEmpty)
            tone.width = 0.75
            tone.space = 0.55
            precondition(tone.customized && tone.activeEffects == ["Width", "Space"])
            tone.crossfeed = 0.15
            tone.boost = 0.50
            precondition(tone.activeEffects == ["Width", "Crossfeed", "Space", "Boost"])
            tone.bypass = true
            precondition(tone.customized && tone.activeEffects.isEmpty)
            precondition(tone.processed.activeEffects.count == 4)
        }
        print("PASS one-shot same-output interruption recovery and two-way Island preset cycle")
        let legacy = #"{"preset":2,"bass":1.25,"presence":0,"air":0,"width":1,"crossfeed":0,"bypass":false}"#
        store.set(Data(legacy.utf8), forKey:"AEQ.output.jack")
        let migrated = wired.load(from:store)
        precondition(migrated.preset == 2 && migrated.bass == 1.25 && migrated.space == 0 && migrated.boost == 0)
        store.set(nil, forKey:"AEQ.output.jack")
        print("PASS pre-Stream saved profile migration")
        var draft = PhoneDraft(route: wired)
        let tone = PhoneTone(preset: 1, bass: 1.25)
        precondition(draft.update(tone, output: wired.identity))
        precondition(wired.load(from: store) == PhoneTone())
        precondition(!wired.save(tone, current: speaker, to: store))
        precondition(wired.save(tone, current: wired, to: store))
        var dry = tone
        dry.bypass = true
        precondition(!wired.save(dry, current: wired, to: store))
        precondition(draft.update(dry, output: wired.identity))
        draft.route = speaker
        precondition(draft.tone == nil && !draft.update(dry, output: wired.identity))
        precondition(speaker.load(from: store) == PhoneTone() && wired.load(from: store) == tone)
        var effects = tone
        effects.space = 0.33
        effects.boost = 0.06
        precondition(wired.save(effects, current: wired, to: store))
        precondition(wired.load(from: store) == effects)
        var sony = PhoneTone(preset: Reference.sony.index, bass: -1, presence: 1, air: 2, width: 1.15, crossfeed: 0.3)
        sony.space = 0.4
        sony.boost = 0.07
        let buds = PhoneTone(preset: Reference.airpods.index, presence: 0.25)
        precondition(wired.save(sony, current: wired, to: store))
        buds.remember(in: store)
        precondition(PhoneTone.profile(.sony, from: store) == sony)
        precondition(PhoneTone.profile(.airpods, from: store) == buds)
        precondition(PhoneTone.profile(.clarity, from: store) == effects)
        precondition(wired.load(from: store) == sony)
        precondition(!buds.isAdjusted(output: sony, from: store))
        precondition(!PhoneTone(preset: Reference.deep.index).isAdjusted(output: sony, from: store))
        var adjusted = buds
        adjusted.bass = 1.25
        precondition(adjusted.isAdjusted(output: sony, from: store))
        print("PASS independent iPhone headphone memories and output default")
        var updated = sony
        updated.space = 0.63
        updated.remember(in: store)
        precondition(wired.load(from: store) == updated)
        precondition(speaker.load(from: store) == PhoneTone())
        precondition(!wired.pin(.airpods, current: speaker, to: store))
        precondition(wired.pin(.airpods, current: wired, to: store))
        precondition(wired.load(from: store) == buds && speaker.load(from: store) == PhoneTone())
        precondition(wired.pin(.sony, current: wired, to: store))
        print("PASS Library headphone choice survives reload without replacing Stream tuning")
        effects.boost = 2
        precondition(!wired.save(effects, current: wired, to: store))
        precondition(wired.load(from: store) == updated)
        store.set(try! JSONEncoder().encode(effects), forKey: "AEQ.output.jack")
        precondition(wired.load(from: store) == PhoneTone())
        print("PASS iOS state: paused import, ephemeral draft, explicit Save, route change and stale edit")
    }
}
