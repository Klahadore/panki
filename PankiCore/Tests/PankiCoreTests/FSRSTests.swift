import Foundation
import Testing
@testable import PankiCore

@Suite struct FSRSTests {
    let fsrs = FSRS()

    @Test func initialStabilityComesFromFirstFourParameters() {
        for rating in Rating.allCases {
            #expect(fsrs.initial(rating).stability == FSRS.defaultParameters[rating.rawValue - 1])
        }
    }

    @Test func initialDifficultyFallsAsRatingImproves() {
        let difficulties = Rating.allCases.map { fsrs.initial($0).difficulty }
        #expect(difficulties == difficulties.sorted(by: >))
        #expect(abs(fsrs.initial(.good).difficulty - 2.11810397) < 1e-6)
        #expect(difficulties.allSatisfy { (1...10).contains($0) })
    }

    @Test func retrievabilityIsNinetyPercentAtStability() {
        for stability in [0.5, 3.0, 40.0, 900.0] {
            let r = fsrs.retrievability(elapsedDays: stability, stability: stability)
            #expect(abs(r - 0.9) < 1e-9)
            #expect(fsrs.retrievability(elapsedDays: 0, stability: stability) == 1)
        }
    }

    @Test func intervalInvertsRetrievability() {
        for retention in [0.75, 0.85, 0.9, 0.95] {
            let days = fsrs.interval(stability: 20, desiredRetention: retention)
            #expect(abs(fsrs.retrievability(elapsedDays: days, stability: 20) - retention) < 1e-9)
        }
        #expect(abs(fsrs.interval(stability: 20, desiredRetention: 0.9) - 20) < 1e-9)
        #expect(fsrs.interval(stability: 20, desiredRetention: 0.8) > 20)
    }

    @Test func successGrowsStabilityAndFailureShrinksIt() {
        let memory = FSRS.Memory(stability: 10, difficulty: 5)
        let again = fsrs.next(memory, .again, elapsedDays: 10)
        let hard = fsrs.next(memory, .hard, elapsedDays: 10)
        let good = fsrs.next(memory, .good, elapsedDays: 10)
        let easy = fsrs.next(memory, .easy, elapsedDays: 10)
        #expect(again.stability < memory.stability)
        #expect(memory.stability < hard.stability)
        #expect(hard.stability < good.stability)
        #expect(good.stability < easy.stability)
        #expect(again.difficulty > hard.difficulty)
        #expect(hard.difficulty > good.difficulty)
        #expect(good.difficulty > easy.difficulty)
    }

    @Test func lateReviewsThatSucceedAreRewardedMore() {
        let memory = FSRS.Memory(stability: 10, difficulty: 5)
        let onTime = fsrs.next(memory, .good, elapsedDays: 10)
        let late = fsrs.next(memory, .good, elapsedDays: 30)
        #expect(late.stability > onTime.stability)
    }

    @Test func sameDayGoodNeverLowersStability() {
        for stability in [0.2, 1.0, 5.0, 100.0] {
            let memory = FSRS.Memory(stability: stability, difficulty: 5)
            #expect(fsrs.next(memory, .good, elapsedDays: 0).stability >= stability)
            #expect(fsrs.next(memory, .easy, elapsedDays: 0).stability >= stability)
            #expect(fsrs.next(memory, .again, elapsedDays: 0).stability < stability)
        }
    }

    /// Expected values from the reference implementation's own test suite
    /// (open-spaced-repetition/py-fsrs, test_memo_state).
    @Test func matchesReferenceMemoryState() {
        var memory = fsrs.initial(.again)
        for elapsed in [0.0, 1, 3, 8, 21] {
            memory = fsrs.next(memory, .good, elapsedDays: elapsed)
        }
        #expect(abs(memory.stability - 53.62691) < 1e-4)
        #expect(abs(memory.difficulty - 6.3574867) < 1e-4)
    }

    @Test func repeatedEasyBottomsOutDifficulty() {
        var memory = fsrs.initial(.easy)
        for _ in 0..<9 { memory = fsrs.next(memory, .easy, elapsedDays: 0) }
        #expect(memory.difficulty == 1)
    }

    @Test func valuesStayInRangeUnderRepeatedFailure() {
        var memory = fsrs.initial(.again)
        for _ in 0..<200 { memory = fsrs.next(memory, .again, elapsedDays: 1) }
        #expect(memory.stability >= FSRS.minStability)
        #expect(memory.difficulty <= 10)
        for _ in 0..<200 { memory = fsrs.next(memory, .easy, elapsedDays: 400) }
        #expect(memory.stability <= FSRS.maxStability)
        #expect(memory.difficulty >= 1)
    }
}
