import Foundation

struct Tone: Equatable, Codable {
    var preset: Reference = .flat
    var bass = 0.0
    var presence = 0.0
    var air = 0.0
    var width = 1.0
    var crossfeed = 0.0

    var space = 0.0
    var boost = 0.0

    var valid: Bool {
        [bass, presence, air].allSatisfy { (-6.0...6.0).contains($0) } &&
        (0.5...1.5).contains(width) && (0.0...1.0).contains(crossfeed) &&
        (0...1).contains(space) && (0...1).contains(boost)
    }

    func apply(_ dsp: OpaquePointer, bypass: Bool) {
        let g = gains
        if bypass {
            pa_reference(dsp, g.number, g.bass, g.presence, g.air)
        } else {
            pa_effects(dsp, g.number, g.bass, g.presence, g.air,
                         Float(width), Float(crossfeed), Float(space), Float(boost))
        }
    }

    var gains: Reference.Gains { preset.gains(bass, presence, air) }

    func trim(_ rate: Double) -> Double {
        let g = gains
        return pa_trim_db(rate, g.number, g.bass, g.presence, g.air)
    }

    func response(_ hz: Double, rate: Double) -> Double {
        let g = gains
        return pa_response(rate, g.number, g.bass, g.presence, g.air, hz)
    }
}

struct RouteMemory {
    private let defaults: UserDefaults?
    private let key = "audio.route.profiles.v1"
    private var tones: [String: Tone]

    init(_ defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        tones = (try? JSONDecoder().decode([String: Tone].self,
                                           from: defaults?.data(forKey: key) ?? Data())) ?? [:]
    }
    func saved(_ output: String) -> Tone? {
        guard let tone = tones[output], tone.valid else { return nil }
        return tone
    }
    func profile(_ preset: Reference, output: String) -> Tone {
        if let prior = saved(output + "#AEQ." + preset.rawValue), prior.preset == preset { return prior }
        if let legacy = saved(output), legacy.preset == preset { return legacy }
        return Tone(preset: preset)
    }
    mutating func save(_ tone: Tone, on output: String) {
        guard tone.valid else { return }
        if let old = saved(output) { tones[output + "#AEQ." + old.preset.rawValue] = old }
        tones[output + "#AEQ." + tone.preset.rawValue] = tone
        tones[output] = tone
        persist()
    }
    mutating func clear(_ preset: Reference, on output: String) {
        tones.removeValue(forKey: output + "#AEQ." + preset.rawValue)
        if tones[output]?.preset == preset {
            tones.removeValue(forKey: output)
        }
        persist()
    }
    func persist() {
        if let data = try? JSONEncoder().encode(tones) { defaults?.set(data, forKey: key) }
    }
}

private struct ProfileKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(intValue: Int) { return nil }
    init?(stringValue: String) { self.stringValue = stringValue }
}

// Earlier route memories and listening-lab copies contain exactly six fields.
extension Tone {
    init(from decoder: Decoder) throws {
        let keys = Set(try decoder.container(keyedBy: ProfileKey.self).allKeys.map(\.stringValue))
        let legacy: Set<String> = ["preset", "bass", "presence", "air", "width", "crossfeed"]
        guard keys == legacy || keys == legacy.union(["space", "boost"]) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                   debugDescription: "Unexpected tuning fields"))
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = try c.decode(Reference.self, forKey: .preset)
        bass = try c.decode(Double.self, forKey: .bass)
        presence = try c.decode(Double.self, forKey: .presence)
        air = try c.decode(Double.self, forKey: .air)
        width = try c.decode(Double.self, forKey: .width)
        crossfeed = try c.decode(Double.self, forKey: .crossfeed)
        space = c.contains(.space) ? try c.decode(Double.self, forKey: .space) : 0
        boost = c.contains(.boost) ? try c.decode(Double.self, forKey: .boost) : 0
    }

    static func pasted(_ raw: String) -> Tone? {
        guard raw.utf8.count < 4096,
              let tone = try? JSONDecoder().decode(Tone.self, from: Data(raw.utf8)),
              tone.valid else { return nil }
        return tone
    }
}
