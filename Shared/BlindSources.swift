import Foundation

@MainActor
extension OwnedPlayer {
    var blindSource: BlindSource? { calibrationSource {} }

    func calibrationSource(beforeSave: @escaping () -> Void) -> BlindSource? {
        guard let transport, let selection, let setting, client != nil, !busy,
              pendingProfile == nil, playback.isPlaying else { return nil }
        let output = PhoneRoute.current()
        let original = values
        let preset = profile
        return BlindSource(base: values.tone(profile), rate: playback.rate, library: true,
            valid: { [self] in
                self.transport === transport && self.selection?.id == selection.id &&
                self.setting?.revision == setting.revision && profile == preset && values == original &&
                !busy && pendingProfile == nil && PhoneRoute.current() == output
            }, playback: { self.playback.isPlaying ? self.playback.generation : nil },
            resume: { [self] in
                willPlay?()
                transport.send(.setPlaying(true))
            }, progress: { self.playback.auditionProgress },
            preview: { transport.send(.audition($0)) },
            commit: { [self] tone in
                beforeSave()
                values = LibraryValues(bass: tone.bass, presence: tone.presence, air: tone.air,
                    width: tone.width, crossfeed: tone.crossfeed, space: tone.space,
                    boost: tone.boost, gain: original.gain)
                tune()
                guard let operation = save() else { return false }
                await operation.value
                return self.selection?.id == selection.id && self.setting?.revision != setting.revision &&
                    self.setting?.values == values && values.tone(profile) == tone
            })
    }
}

#if os(macOS)
@MainActor
extension AudioModel {
    var blindSource: BlindSource? {
        guard active, enhancementEnabled, !stopping, calibrationRouteValid, let route,
              !inLibrary || (deck.client != nil && deck.record != nil && deck.worker != nil &&
                             !deck.saving && !deck.conflict && deck.pendingProfile == nil)
        else { return nil }
        let expected = revision, identity = deck.identity, song = deck.selected?.id
        let library = inLibrary
        let worker = library ? deck.worker : nil
        let systemGeneration = UUID()
        let initial = tone.values(gain: deck.gain).tone(tone.preset)
        return BlindSource(base: initial, rate: effectiveRate, library: inLibrary,
            valid: { [self] in
                !stopping && enhancementEnabled && inLibrary == library && revision == expected &&
                self.route == route && calibrationRouteValid &&
                (!library || (deck.identity == identity && deck.worker === worker && deck.selected?.id == song &&
                              !deck.saving && !deck.conflict && deck.pendingProfile == nil))
            }, playback: { self.active ? (library ? self.deck.state.generation : systemGeneration) : nil },
            resume: { worker?.send(.setPlaying(true)) },
            progress: { library ? self.deck.state.auditionProgress : self.meter.auditionProgress },
            preview: { [self] preview in
                if let worker { worker.send(.audition(preview)) }
                else { auditionSystem(preview) }
            },
            commit: { [self] next in
                edit(Tone(preset: next.reference, bass: next.bass, presence: next.presence,
                          air: next.air, width: next.width, crossfeed: next.crossfeed,
                          space: next.space, boost: next.boost), source: "Tune by Ear")
                guard calibrationRouteValid, self.route == route else { return false }
                if inLibrary {
                    let before = deck.record?.presets[tone.preset.rawValue]?.revision
                    guard let operation = saveTrack() else { return false }
                    await operation.value
                    return deck.identity == identity && deck.selected?.id == song &&
                        deck.record?.presets[next.reference.rawValue]?.revision != before &&
                        deck.record?.profile(next.reference)?.values(gain: deck.gain).tone(next.reference) == next
                }
                remember(revision)
                return saved == tone && self.route == route
            })
    }
}
#endif
