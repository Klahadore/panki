import Foundation

public struct Deck: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var newPerDay: Int
    public var reviewsPerDay: Int
    /// Target probability of recalling a card when it comes up for review.
    public var desiredRetention: Double
    public var createdAt: Date

    public init(
        id: Int64, name: String, newPerDay: Int = 20, reviewsPerDay: Int = 200,
        desiredRetention: Double = 0.9, createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.newPerDay = newPerDay
        self.reviewsPerDay = reviewsPerDay
        self.desiredRetention = desiredRetention
        self.createdAt = createdAt
    }
}

/// A note is the markdown the user wrote. It produces one card, or one card per cloze.
public struct Note: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var deckID: Int64
    public var text: String
    public var createdAt: Date
    public var modifiedAt: Date
}

public enum CardState: Int, Codable, Sendable {
    case new = 0
    case learning = 1
    case review = 2
    case relearning = 3
}

public enum Rating: Int, Codable, CaseIterable, Sendable {
    case again = 1
    case hard = 2
    case good = 3
    case easy = 4

    public var title: String {
        switch self {
        case .again: "Again"
        case .hard: "Hard"
        case .good: "Good"
        case .easy: "Easy"
        }
    }
}

public struct Card: Identifiable, Hashable, Codable, Sendable {
    public var id: Int64
    public var noteID: Int64
    public var deckID: Int64
    /// Which face of the note this card shows: 0 for a basic card, the cloze number for a cloze.
    public var ordinal: Int
    public var state: CardState
    public var due: Date
    public var stability: Double?
    public var difficulty: Double?
    /// Index into the (re)learning steps.
    public var step: Int
    /// The interval in days the card was last scheduled for (0 while learning).
    public var scheduledDays: Int
    public var lastReview: Date?
    public var reps: Int
    public var lapses: Int
    public var suspended: Bool

    public init(
        id: Int64, noteID: Int64, deckID: Int64, ordinal: Int = 0, state: CardState = .new,
        due: Date = Date(), stability: Double? = nil, difficulty: Double? = nil, step: Int = 0,
        scheduledDays: Int = 0, lastReview: Date? = nil, reps: Int = 0, lapses: Int = 0,
        suspended: Bool = false
    ) {
        self.id = id
        self.noteID = noteID
        self.deckID = deckID
        self.ordinal = ordinal
        self.state = state
        self.due = due
        self.stability = stability
        self.difficulty = difficulty
        self.step = step
        self.scheduledDays = scheduledDays
        self.lastReview = lastReview
        self.reps = reps
        self.lapses = lapses
        self.suspended = suspended
    }
}

public struct DeckCounts: Equatable, Sendable {
    public var new = 0
    public var learning = 0
    public var review = 0
    public var total: Int { new + learning + review }
    public init(new: Int = 0, learning: Int = 0, review: Int = 0) {
        self.new = new
        self.learning = learning
        self.review = review
    }
}

/// A note plus what the list needs to know about its cards.
public struct NoteSummary: Identifiable, Hashable, Sendable {
    public var note: Note
    public var cardCount: Int
    /// Earliest due date among cards that have been studied; nil if all are new.
    public var nextDue: Date?
    public var suspended: Bool
    public var id: Int64 { note.id }
}

/// What the study screen shows: a card, its note, and the rendered sides.
public struct StudyItem: Identifiable, Hashable, Sendable {
    public var card: Card
    public var note: Note
    public var face: CardFace
    public var id: Int64 { card.id }
}
