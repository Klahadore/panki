import Foundation

/// FSRS-6, the memory model Anki uses. It tracks two numbers per card:
/// stability (days until recall probability drops to 90%) and difficulty (1...10).
public struct FSRS: Sendable {
    public struct Memory: Equatable, Sendable {
        public var stability: Double
        public var difficulty: Double
        public init(stability: Double, difficulty: Double) {
            self.stability = stability
            self.difficulty = difficulty
        }
    }

    /// The FSRS-6 default parameters, as shipped in Anki.
    public static let defaultParameters: [Double] = [
        0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001, 1.8722, 0.1666, 0.796,
        1.4835, 0.0614, 0.2629, 1.6483, 0.6014, 1.8729, 0.5425, 0.0912, 0.0658, 0.1542,
    ]

    static let minStability = 0.001
    static let maxStability = 36500.0

    public var w: [Double]

    public init(parameters: [Double] = FSRS.defaultParameters) {
        precondition(parameters.count == 21, "FSRS-6 takes 21 parameters")
        w = parameters
    }

    var decay: Double { -w[20] }
    var factor: Double { pow(0.9, 1 / decay) - 1 }

    /// Probability of recalling a card `elapsedDays` after its last review.
    public func retrievability(elapsedDays: Double, stability: Double) -> Double {
        pow(1 + factor * max(elapsedDays, 0) / stability, decay)
    }

    /// Days until retrievability falls to `desiredRetention`.
    public func interval(stability: Double, desiredRetention: Double) -> Double {
        stability / factor * (pow(desiredRetention, 1 / decay) - 1)
    }

    /// Memory state after the very first review of a card.
    public func initial(_ rating: Rating) -> Memory {
        Memory(
            stability: clampStability(w[rating.rawValue - 1]),
            difficulty: clampDifficulty(initialDifficulty(rating))
        )
    }

    /// Memory state after a later review. `elapsedDays` is whole days since the last
    /// review; 0 means the same day, which uses the short-term formula.
    public func next(_ memory: Memory, _ rating: Rating, elapsedDays: Double) -> Memory {
        let s = memory.stability
        let d = memory.difficulty
        let stability: Double
        if elapsedDays < 1 {
            stability = shortTermStability(s, rating)
        } else {
            let r = retrievability(elapsedDays: elapsedDays, stability: s)
            stability = rating == .again
                ? forgetStability(d: d, s: s, r: r)
                : recallStability(d: d, s: s, r: r, rating)
        }
        return Memory(stability: clampStability(stability), difficulty: nextDifficulty(d, rating))
    }

    // MARK: - Formulas

    private func initialDifficulty(_ rating: Rating) -> Double {
        w[4] - exp(w[5] * Double(rating.rawValue - 1)) + 1
    }

    private func nextDifficulty(_ d: Double, _ rating: Rating) -> Double {
        let delta = -w[6] * Double(rating.rawValue - 3)
        let damped = d + delta * (10 - d) / 9
        let reverted = w[7] * initialDifficulty(.easy) + (1 - w[7]) * damped
        return clampDifficulty(reverted)
    }

    private func recallStability(d: Double, s: Double, r: Double, _ rating: Rating) -> Double {
        let hardPenalty = rating == .hard ? w[15] : 1
        let easyBonus = rating == .easy ? w[16] : 1
        return s * (1 + exp(w[8]) * (11 - d) * pow(s, -w[9]) * (exp((1 - r) * w[10]) - 1)
            * hardPenalty * easyBonus)
    }

    private func forgetStability(d: Double, s: Double, r: Double) -> Double {
        let longTerm = w[11] * pow(d, -w[12]) * (pow(s + 1, w[13]) - 1) * exp((1 - r) * w[14])
        let shortTerm = s / exp(w[17] * w[18])
        return min(longTerm, shortTerm)
    }

    private func shortTermStability(_ s: Double, _ rating: Rating) -> Double {
        var increase = exp(w[17] * (Double(rating.rawValue - 3) + w[18])) * pow(s, -w[19])
        if rating != .again { increase = max(increase, 1) }
        return s * increase
    }

    private func clampStability(_ s: Double) -> Double {
        min(max(s, Self.minStability), Self.maxStability)
    }

    private func clampDifficulty(_ d: Double) -> Double {
        min(max(d, 1), 10)
    }
}
