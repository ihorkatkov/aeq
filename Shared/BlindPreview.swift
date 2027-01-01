extension BlindPreview {
    // Called only on the host's serialized DSP control queue.
    static func publish(_ preview: Self?, to mix: UnsafeMutablePointer<BlindMix>) {
        guard let preview else { blind_select(mix, 0); return }
        if preview.configure, let a = blind_first(mix), let b = blind_second(mix) {
            preview.pair.a.apply(to: a)
            preview.pair.b.apply(to: b)
        }
        blind_select(mix, preview.request)
    }
}
