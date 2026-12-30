import Foundation
import Testing
@testable import PankiCore

@Suite struct SchedulerTests {
    let scheduler: Scheduler
    /// Noon UTC, comfortably inside a study day.
    let now = Date(timeIntervalSince1970: 1_800_014_400)

    init() {
        var scheduler = Scheduler()
        scheduler.fuzz = false
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        scheduler.calendar = calendar
        self.scheduler = scheduler
    }

    func newCard() -> Card { Card(id: 1, noteID: 1, deckID: 1, due: now) }

    @Test func newCardWalksThroughLearningSteps() {
        let first = scheduler.answer(newCard(), .good, now: now)
        #expect(first.state == .learning)
        #expect(first.step == 1)
        #expect(first.due == now.addingTimeInterval(600))

        let later = now.addingTimeInterval(600)
        let second = scheduler.answer(first, .good, now: later)
        #expect(second.state == .review)
        #expect(second.scheduledDays >= 1)
        #expect(second.due == scheduler.calendar.date(
            byAdding: .day, value: second.scheduledDays, to: scheduler.startOfDay(later)))
        #expect(second.reps == 2)
    }

    /// The interval history the reference implementation expects for this rating
    /// sequence (open-spaced-repetition/py-fsrs, test_review_card).
    @Test func matchesReferenceIntervalHistory() {
        let ratings: [Rating] = [
            .good, .good, .good, .good, .good, .good, .again, .again, .good, .good, .good, .good, .good,
        ]
        var card = newCard()
        var clock = now
        var history: [Int] = []
        for rating in ratings {
            card = scheduler.answer(card, rating, now: clock)
            history.append(card.scheduledDays)
            // Review again when due; day-interval cards are due at 4am, so move to midday.
            clock = card.state == .review ? card.due.addingTimeInterval(8 * 3600) : card.due
        }
        #expect(history == [0, 2, 11, 46, 163, 498, 0, 0, 2, 4, 7, 12, 21])
    }

    @Test func againAndHardStayOnFirstStep() {
        let again = scheduler.answer(newCard(), .again, now: now)
        #expect(again.state == .learning)
        #expect(again.step == 0)
        #expect(again.due == now.addingTimeInterval(60))

        let hard = scheduler.answer(newCard(), .hard, now: now)
        #expect(hard.step == 0)
        #expect(hard.due == now.addingTimeInterval(330))
    }

    @Test func easyGraduatesImmediatelyAndBeatsGood() {
        let easy = scheduler.answer(newCard(), .easy, now: now)
        #expect(easy.state == .review)
        let learning = scheduler.answer(newCard(), .good, now: now)
        let good = scheduler.answer(learning, .good, now: now.addingTimeInterval(600))
        #expect(easy.scheduledDays > good.scheduledDays)
    }

    @Test func lapseGoesToRelearningThenBackToReview() {
        var card = scheduler.answer(newCard(), .easy, now: now)
        let dueDay = card.due.addingTimeInterval(3600)
        let lapsed = scheduler.answer(card, .again, now: dueDay)
        #expect(lapsed.state == .relearning)
        #expect(lapsed.lapses == 1)
        #expect(lapsed.due == dueDay.addingTimeInterval(600))
        #expect(lapsed.stability! < card.stability!)

        card = scheduler.answer(lapsed, .good, now: dueDay.addingTimeInterval(600))
        #expect(card.state == .review)
        #expect(card.scheduledDays >= 1)
    }

    @Test func reviewIntervalsAreStrictlyOrdered() {
        var card = scheduler.answer(newCard(), .easy, now: now)
        var clock = now
        for _ in 0..<6 {
            clock = card.due.addingTimeInterval(3600)
            let preview = scheduler.preview(card, now: clock)
            let hard = preview[.hard]!.scheduledDays
            let good = preview[.good]!.scheduledDays
            let easy = preview[.easy]!.scheduledDays
            #expect(hard < good)
            #expect(good < easy)
            #expect(preview[.again]!.state == .relearning)
            card = preview[.good]!
        }
        #expect(card.scheduledDays > 30)
    }

    @Test func lowerRetentionMeansLongerIntervals() {
        var relaxed = scheduler
        relaxed.desiredRetention = 0.8
        let strict = scheduler.answer(newCard(), .easy, now: now)
        let loose = relaxed.answer(newCard(), .easy, now: now)
        #expect(loose.scheduledDays > strict.scheduledDays)
    }

    @Test func intervalsRespectTheMaximum() {
        var capped = scheduler
        capped.maximumInterval = 5
        var card = capped.answer(newCard(), .easy, now: now)
        for _ in 0..<5 {
            card = capped.answer(card, .easy, now: card.due.addingTimeInterval(60))
            #expect(card.scheduledDays <= 5)
        }
    }

    @Test func studyDayStartsAtFourAM() {
        let calendar = scheduler.calendar
        let threeAM = calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 3))!
        let fiveAM = calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 5))!
        #expect(scheduler.startOfDay(threeAM)
            == calendar.date(from: DateComponents(year: 2027, month: 3, day: 9, hour: 4))!)
        #expect(scheduler.startOfDay(fiveAM)
            == calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 4))!)
    }

    @Test func lateNightReviewCountsAsSameDay() {
        var card = newCard()
        card.lastReview = scheduler.calendar.date(
            from: DateComponents(year: 2027, month: 3, day: 9, hour: 23))!
        let twoAM = scheduler.calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 2))!
        let sixAM = scheduler.calendar.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 6))!
        #expect(scheduler.elapsedDays(card, now: twoAM) == 0)
        #expect(scheduler.elapsedDays(card, now: sixAM) == 1)
    }

    @Test func fuzzStaysInRangeAndIsStablePerReview() {
        var fuzzy = scheduler
        fuzzy.fuzz = true
        for id in Int64(1)...200 {
            let card = Card(id: id, noteID: id, deckID: 1, reps: Int(id % 7))
            #expect(fuzzy.fuzzed(2, card: card) == 2)
            let value = fuzzy.fuzzed(100, card: card)
            #expect((92...108).contains(value))
            #expect(fuzzy.fuzzed(100, card: card) == value)
        }
        let spread = Set((Int64(1)...200).map { fuzzy.fuzzed(100, card: Card(id: $0, noteID: 1, deckID: 1)) })
        #expect(spread.count > 5)
    }

    @Test func labelsReadNaturally() {
        #expect(Scheduler.label(for: 30) == "<1m")
        #expect(Scheduler.label(for: 600) == "10m")
        #expect(Scheduler.label(for: 2 * 3600) == "2h")
        #expect(Scheduler.label(for: 4 * 86400) == "4d")
        #expect(Scheduler.label(for: 60 * 86400) == "2.0mo")
        #expect(Scheduler.label(for: 730 * 86400) == "2.0y")
    }
}
