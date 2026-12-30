import Foundation

/// One line of a review log. Logs are append-only JSON Lines files, one per device, in
/// `.panki/reviews/`. Three kinds of event share the format:
///
/// - a review: `card`, `rating`, `before`, and the card's resulting schedule;
/// - a suspend or resume: `card` and `suspended`;
/// - a renamed note file: `rename` (old file name) and `to` (new file name).
struct LogEvent: Codable, Equatable {
    /// When it happened. For a review this is also the card's last review time.
    var t: Date
    var card: String?

    var rating: Int?
    var before: String?
    var state: String?
    var due: Date?
    var stability: Double?
    var difficulty: Double?
    var step: Int?
    var days: Int?
    var reps: Int?
    var lapses: Int?

    var suspended: Bool?

    var rename: String?
    var to: String?

    init(t: Date) {
        self.t = t
    }

    /// A review of `card` that left it as `next`.
    init(review card: Card, rating: Rating, next: Card, at time: Date) {
        t = time
        self.card = card.key
        self.rating = rating.rawValue
        before = card.state.name
        state = next.state.name
        due = next.due
        stability = next.stability
        difficulty = next.difficulty
        step = next.step
        days = next.scheduledDays
        reps = next.reps
        lapses = next.lapses
    }
}

enum LogCodec {
    private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// The event as one line of JSON, without the trailing newline.
    static func encode(_ event: LogEvent) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(dateStyle))
        }
        return String(decoding: try encoder.encode(event), as: UTF8.self)
    }

    /// Returns nil for a line that isn't a valid event, so a damaged line is skipped
    /// rather than stopping the whole log from loading.
    static func decode(_ line: String) -> LogEvent? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? dateStyle.parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)"))
        }
        return try? decoder.decode(LogEvent.self, from: Data(line.utf8))
    }
}

/// The optional `deck.json` in a deck's folder.
struct DeckSettings: Codable, Equatable {
    var newPerDay = Deck.defaultNewPerDay
    var reviewsPerDay = Deck.defaultReviewsPerDay
    var desiredRetention = Deck.defaultRetention

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        newPerDay = try container.decodeIfPresent(Int.self, forKey: .newPerDay) ?? Deck.defaultNewPerDay
        reviewsPerDay = try container.decodeIfPresent(Int.self, forKey: .reviewsPerDay) ?? Deck.defaultReviewsPerDay
        desiredRetention = try container.decodeIfPresent(Double.self, forKey: .desiredRetention) ?? Deck.defaultRetention
    }

    var isDefault: Bool { self == DeckSettings() }
}
