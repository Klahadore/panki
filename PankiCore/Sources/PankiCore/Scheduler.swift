import Foundation

/// Decides when a card comes back, the way Anki does with FSRS turned on:
/// new and lapsed cards walk through short (re)learning steps, then FSRS picks
/// the interval in days.
public struct Scheduler: Sendable {
    public var fsrs = FSRS()
    public var learningSteps: [TimeInterval] = [60, 600]
    public var relearningSteps: [TimeInterval] = [600]
    public var desiredRetention = 0.9
    public var maximumInterval = 36500
    /// Spread reviews out a little so cards added together don't stay glued together.
    public var fuzz = true
    public var calendar = Calendar.current

    /// A study day runs from 4am to 4am, so late-night reviews count for the day before.
    public static let dayCutoffHour = 4
    /// With nothing else to do, learning cards due within this window are shown early.
    public static let learnAheadLimit: TimeInterval = 20 * 60

    public init() {}

    public init(deck: Deck) {
        desiredRetention = deck.desiredRetention
    }

    /// The 4am that started the study day containing `date`.
    public func startOfDay(_ date: Date) -> Date {
        let shifted = date.addingTimeInterval(-Double(Self.dayCutoffHour) * 3600)
        let midnight = calendar.startOfDay(for: shifted)
        return calendar.date(byAdding: .hour, value: Self.dayCutoffHour, to: midnight) ?? midnight
    }

    /// The card as it will be after answering with `rating`.
    public func answer(_ card: Card, _ rating: Rating, now: Date = Date()) -> Card {
        var next = card
        let memory = memory(after: rating, card, now: now)
        next.stability = memory.stability
        next.difficulty = memory.difficulty
        next.lastReview = now
        next.reps += 1

        func review(days: Int) {
            next.state = .review
            next.step = 0
            next.scheduledDays = days
            next.due = calendar.date(byAdding: .day, value: days, to: startOfDay(now)) ?? now
        }
        func step(_ state: CardState, _ index: Int, delay: TimeInterval) {
            next.state = state
            next.step = index
            next.scheduledDays = 0
            next.due = now.addingTimeInterval(delay)
        }

        let intervals = reviewIntervals(card, now: now)

        switch card.state {
        case .new, .learning, .relearning:
            let relearning = card.state == .relearning
            let steps = relearning ? relearningSteps : learningSteps
            let state: CardState = relearning ? .relearning : .learning
            guard !steps.isEmpty else {
                review(days: rating == .again ? 1 : intervals[rating] ?? 1)
                break
            }
            let current = card.state == .new ? 0 : min(card.step, steps.count - 1)
            switch rating {
            case .again:
                step(state, 0, delay: steps[0])
            case .hard:
                // Repeats the current step. On the first step Anki uses the midpoint of the
                // first two steps so that Hard is not identical to Again.
                let delay: TimeInterval
                if current == 0 {
                    delay = steps.count > 1 ? (steps[0] + steps[1]) / 2 : min(steps[0] * 1.5, steps[0] + 86400)
                } else {
                    delay = steps[current]
                }
                step(state, current, delay: delay)
            case .good:
                if current + 1 < steps.count {
                    step(state, current + 1, delay: steps[current + 1])
                } else {
                    review(days: intervals[.good] ?? 1)
                }
            case .easy:
                review(days: intervals[.easy] ?? 1)
            }
        case .review:
            if rating == .again {
                next.lapses += 1
                if relearningSteps.isEmpty {
                    review(days: 1)
                } else {
                    step(.relearning, 0, delay: relearningSteps[0])
                }
            } else {
                review(days: intervals[rating] ?? 1)
            }
        }
        return next
    }

    /// What each button would do, for showing intervals on the buttons.
    public func preview(_ card: Card, now: Date = Date()) -> [Rating: Card] {
        var result: [Rating: Card] = [:]
        for rating in Rating.allCases {
            result[rating] = answer(card, rating, now: now)
        }
        return result
    }

    /// Time from `now` until the card is due, as shown on an answer button.
    public func delay(of card: Card, from now: Date) -> TimeInterval {
        card.state == .review ? Double(card.scheduledDays) * 86400 : card.due.timeIntervalSince(now)
    }

    // MARK: - Internals

    func memory(after rating: Rating, _ card: Card, now: Date) -> FSRS.Memory {
        guard let stability = card.stability, let difficulty = card.difficulty else {
            return fsrs.initial(rating)
        }
        return fsrs.next(
            FSRS.Memory(stability: stability, difficulty: difficulty), rating,
            elapsedDays: Double(elapsedDays(card, now: now))
        )
    }

    /// Whole study days since the last review.
    func elapsedDays(_ card: Card, now: Date) -> Int {
        guard let last = card.lastReview else { return 0 }
        let days = calendar.dateComponents([.day], from: startOfDay(last), to: startOfDay(now)).day ?? 0
        return max(days, 0)
    }

    /// Day intervals for Hard, Good and Easy, kept in strictly increasing order like Anki.
    func reviewIntervals(_ card: Card, now: Date) -> [Rating: Int] {
        func days(_ rating: Rating) -> Int {
            let memory = memory(after: rating, card, now: now)
            let raw = fsrs.interval(stability: memory.stability, desiredRetention: desiredRetention)
            let whole = raw.isFinite ? Int(min(raw.rounded(), Double(maximumInterval))) : maximumInterval
            return fuzzed(min(max(whole, 1), maximumInterval), card: card)
        }
        var hard = days(.hard)
        var good = days(.good)
        var easy = days(.easy)
        if card.state == .review {
            hard = min(hard, good)
            good = max(good, hard + 1)
        }
        easy = max(easy, good + 1)
        return [.hard: hard, .good: min(good, maximumInterval), .easy: min(easy, maximumInterval)]
    }

    /// Anki's fuzz: no change under 3 days, then a range that widens slowly with the interval.
    /// Seeded per card and review so the buttons and the result always agree.
    func fuzzed(_ interval: Int, card: Card) -> Int {
        guard fuzz, interval >= 3 else { return interval }
        let i = Double(interval)
        var delta = 1.0
        delta += 0.15 * (min(i, 7) - 2.5)
        if i > 7 { delta += 0.1 * (min(i, 20) - 7) }
        if i > 20 { delta += 0.05 * (i - 20) }
        let lower = max(2, Int((i - delta).rounded()))
        let upper = max(lower, min(maximumInterval, Int((i + delta).rounded())))

        var seed = UInt64(bitPattern: card.id) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(card.reps)
        seed = (seed ^ (seed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        seed = (seed ^ (seed >> 27)) &* 0x94D0_49BB_1331_11EB
        seed ^= seed >> 31
        let unit = Double(seed >> 11) / Double(1 << 53)
        return min(upper, lower + Int(unit * Double(upper - lower + 1)))
    }
}

public extension Scheduler {
    /// "<1m", "10m", "3h", "4d", "2.1mo", "1.5y"
    static func label(for delay: TimeInterval) -> String {
        let seconds = max(delay, 0)
        if seconds < 60 { return "<1m" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded()))m" }
        if seconds < 86400 { return "\(Int((seconds / 3600).rounded()))h" }
        let days = seconds / 86400
        if days < 30 { return "\(Int(days.rounded()))d" }
        if days < 365 { return String(format: "%.1fmo", days / 30) }
        return String(format: "%.1fy", days / 365)
    }
}
