import Foundation

@main enum BlindTests {
    static func main() {
        var equal = BlindAB(base: PhoneTone(), boost: true, seed: 1)
        for _ in 0..<12 {
            equal.listen(.a, seconds: 2)
            equal.listen(.b, seconds: 2)
            equal.markEquivalent()
            precondition(!equal.ready && !equal.vote(.a) && !equal.vote(.b))
            equal.listen(.a, seconds: 0.1)
            precondition(equal.ready)
            equal.markEquivalent()
            precondition(equal.vote(nil))
        }
        let control = BlindPreview(pair: equal.pair!, side: .a, configure: true)
        precondition(control.request >> 31 == 1)
        equal.markEquivalent()
        equal.listen(.a, seconds: 2)
        equal.listen(.b, seconds: 2)
        precondition(equal.vote(.a) && equal.wins == 0)
        var higherA = 0
        for seed in 0..<500 {
            let boost = seed.isMultiple(of: 2)
            let space = seed % 4 < 2
            let base = PhoneTone(preset: seed % 5, crossfeed: 0.21)
            var game = BlindAB(base: base, boost: boost, space: space, seed: UInt64(seed))
            var repeatGame = game
            for i in 0..<15 {
                precondition(game.index == i && game.checking == (i >= 12))
                let pair = game.pair!
                precondition(pair == repeatGame.pair && pair.a.valid && pair.b.valid)
                precondition(pair.a.reference == base.reference && pair.b.reference == base.reference)
                precondition(space || (pair.a.space == 0 && pair.b.space == 0))
                precondition(boost || (pair.a.boost == 0 && pair.b.boost == 0))
                precondition(!game.vote(.a))
                game.listen(.a, seconds: .infinity)
                game.listen(.b, seconds: .nan)
                game.listen(.a, seconds: -1)
                precondition(game.secondsA == 0 && game.secondsB == 0)
                game.listen(.a, seconds: 1.5)
                game.listen(.b, seconds: 1.49)
                precondition(!game.vote(nil))
                game.listen(.b, seconds: 0.01)
                let chooseA = BlindAB.Axis.allCases.contains { pair.a[keyPath: $0.path] > pair.b[keyPath: $0.path] }
                if i < 12 && chooseA { higherA += 1 }
                let vote: BlindAB.Side = chooseA ? .a : .b
                repeatGame.listen(.a, seconds: 2)
                repeatGame.listen(.b, seconds: 2)
                precondition(game.vote(vote) && repeatGame.vote(vote))
            }
            precondition(!game.vote(nil) && game.pair == nil && game.passed && game.confidence == 3)
            precondition(game.result.bass == 1.5 && game.result.width == 1.15 && game.result.crossfeed == base.crossfeed)
            precondition(game.result.space == (space ? 0.35 : 0))
            precondition(game.result.boost == (boost ? 0.35 : 0))
            for choice: BlindAB.Side? in [.a, .b, nil] {
                var biased = BlindAB(base: base, boost: boost, space: space, seed: UInt64(seed))
                for _ in 0..<15 {
                    biased.listen(.a, seconds: 2)
                    biased.listen(.b, seconds: 2)
                    precondition(biased.vote(choice))
                }
                precondition(!biased.passed && biased.result == base && biased.confidence == 0)
            }
        }
        precondition((2800...3200).contains(higherA))
        for bass in [Double.nan, .infinity, -6, 6] {
            var game = BlindAB(base: PhoneTone(bass: bass, width: 1.5), boost: true, seed: 0)
            while let pair = game.pair {
                precondition(pair.a.valid && pair.b.valid)
                game.listen(.a, seconds: 2)
                game.listen(.b, seconds: 2)
                game.vote(game.checking ? nil : .b)
            }
            precondition(game.result == game.base)
        }
        print("PASS Blind A/B • 500 seeds, all profiles, symmetry, convergence, gate, fallback and bounds")
    }
}
