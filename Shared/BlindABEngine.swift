import Foundation

/// A blocked preference experiment, independent of the audio host and wall clock.
struct BlindAB {
    enum Side { case a, b }
    struct Pair: Equatable {
        let a, b: PhoneTone
        subscript(_ side: Side) -> PhoneTone { side == .a ? a : b }
    }
    enum Axis: String, CaseIterable {
        case bass, presence, air, width, space, boost
        var path: WritableKeyPath<PhoneTone, Double> {
            switch self {
            case .bass: return \.bass
            case .presence: return \.presence
            case .air: return \.air
            case .width: return \.width
            case .space: return \.space
            case .boost: return \.boost
            }
        }
        var range: ClosedRange<Double> {
            switch self {
            case .width: return 0.5...1.5
            case .space, .boost: return 0...1
            default: return -6...6
            }
        }
        var step: Double {
            switch self {
            case .width: return 0.15
            case .space, .boost: return 0.35
            default: return 1.5
            }
        }
    }
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
    }

    let base: PhoneTone
    private var schedule: [Axis]
    private var orientations: [Bool]
    private var starts: [Side]
    var first: Side { finished ? .a : starts[index] }
    private var proposal: PhoneTone
    private var visited = Set<Axis>()
    private(set) var index = 0
    private(set) var wins = 0
    private var verifiedSides = Set<Side>()
    private(set) var secondsA = 0.0
    private(set) var secondsB = 0.0
    static let minimum = 1.5
    private(set) var equivalent = false
    var ready: Bool { !equivalent && !finished && secondsA >= Self.minimum && secondsB >= Self.minimum }
    var finished: Bool { index == 15 }
    var checking: Bool { index >= 12 }
    var passed: Bool { finished && wins >= 2 && verifiedSides.count == 2 && proposal != base }
    var result: PhoneTone { passed ? proposal : base }
    var confidence: Int { passed ? wins : 0 }
    var explanation: String {
        if proposal == base { return "No preferred change emerged. Your tuning is unchanged." }
        if wins >= 2 && !passed { return "Your choice changed when we swapped sides. Your tuning is unchanged." }
        return "The new sound wasn’t consistently preferred. Your tuning is unchanged."
    }

    init(base: PhoneTone, boost: Bool, space: Bool = false, seed: UInt64 = .random(in: .min ... .max)) {
        self.base = base.valid ? base.processed : PhoneTone()
        proposal = self.base
        var rng = Generator(state: seed)
        let axes = Axis.allCases.filter { (boost || $0 != .boost) && (space || $0 != .space) }
        schedule = axes.shuffled(using: &rng) + axes.shuffled(using: &rng)
        schedule += Array(axes.shuffled(using: &rng).prefix(12 - schedule.count))
        orientations = (0..<12).map { _ in Bool.random(using: &rng) }
        starts = (0..<12).map { _ in Bool.random(using: &rng) ? .a : .b }
        starts += [Side.a, .b, Bool.random(using: &rng) ? .a : .b].shuffled(using: &rng)
        orientations += [true, false, Bool.random(using: &rng)].shuffled(using: &rng)
    }

    var pair: Pair? {
        guard !finished else { return nil }
        var low = base, high = proposal
        if !checking {
            let axis = schedule[index], path = axis.path
            low = proposal
            let center = proposal[keyPath: path]
            let initial = base[keyPath: path]
            if !visited.contains(axis) || center == initial {
                let step = axis.step * (visited.contains(axis) ? 0.5 : 1)
                low[keyPath: path] = max(axis.range.lowerBound, center - step)
                high[keyPath: path] = min(axis.range.upperBound, center + step)
            } else {
                // Challenge a first-pass change against the unchanged setting.
                low[keyPath: path] = min(center, initial)
                high[keyPath: path] = max(center, initial)
            }
        }
        return orientations[index] ? Pair(a: high, b: low) : Pair(a: low, b: high)
    }

    mutating func resetListening() {
        equivalent = false
        secondsA = 0
        secondsB = 0
    }

    mutating func markEquivalent() {
        guard let pair, pair.a != pair.b else { return }
        equivalent = true
    }

    mutating func listen(_ side: Side, seconds: Double) {
        guard !finished, seconds.isFinite, seconds > 0 else { return }
        equivalent = false
        if side == .a { secondsA = min(Self.minimum, secondsA + seconds) }
        else { secondsB = min(Self.minimum, secondsB + seconds) }
    }

    @discardableResult mutating func vote(_ choice: Side?) -> Bool {
        guard ready || (equivalent && choice == nil), let pair else { return false }
        if checking {
            if let choice, pair[choice] == proposal, proposal != base {
                wins += 1
                verifiedSides.insert(choice)
            }
        } else {
            let axis = schedule[index]
            visited.insert(axis)
            proposal[keyPath: axis.path] = (choice.map { pair[$0] } ?? base)[keyPath: axis.path]
        }
        resetListening()
        index += 1
        return true
    }
}

struct BlindPreview {
    let pair: BlindAB.Pair
    let side: BlindAB.Side
    let configure: Bool
    private let nonce = UInt32.random(in: 1...0x1fffffff)
    var request: UInt32 {
        // Only a deliberate A/A control may earn time on equal audio.
        (nonce << 2) | (side == .a ? 1 : 2) | (pair.a == pair.b ? 0x80000000 : 0)
    }
}
