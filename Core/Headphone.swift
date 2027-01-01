/// Stable storage IDs for headphone settings. Stream and Mac profiles use the raw names.
enum Reference: String, CaseIterable, Codable, Sendable {
    case flat, clarity, deep, airpods, sony

    var next: Reference {
        let options = Self.allCases
        let current = options.firstIndex(of: self) ?? 0
        return options[(current + 1) % options.count]
    }

    var previous: Reference {
        let options = Self.allCases
        let current = options.firstIndex(of: self) ?? 0
        return options[(current + options.count - 1) % options.count]
    }

    var index: Int {
        switch self {
        case .flat: return 0
        case .clarity: return 1
        case .deep: return 2
        case .airpods: return 3
        case .sony: return 4
        }
    }

    var name: String {
        switch self {
        case .airpods: return "AirPods Pro"
        case .sony: return "Sony WH"
        default: return rawValue.capitalized
        }
    }

    var fullName: String {
        self == .clarity || self == .deep ? "Aventho " + name : name
    }

    var caption: String {
        switch self {
        case .flat: return "No correction"
        case .clarity: return "Vocal focus"
        case .deep: return "Fuller low end"
        case .airpods: return "Airy vocals"
        case .sony: return "Lighter bass · WH-1000XM series"
        }
    }

    // Native hosts and both WASM labs share the same C preset IDs.
    func gains(_ bass: Double, _ presence: Double, _ air: Double) -> Gains {
        Gains(Int32(index), Float(bass), Float(presence), Float(air))
    }

    struct Gains {
        let number: Int32
        let bass, presence, air: Float
        init(_ number: Int32, _ bass: Float, _ presence: Float, _ air: Float) {
            self.number = number
            self.bass = bass
            self.presence = presence
            self.air = air
        }
    }
}
