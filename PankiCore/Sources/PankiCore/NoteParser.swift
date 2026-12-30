import Foundation

/// One side-pair produced by a note.
public struct CardFace: Hashable, Sendable {
    public var ordinal: Int
    public var front: String
    public var back: String
    /// A cloze answer replaces the question; a basic answer is shown under it.
    public var isCloze: Bool
}

/// Turns the markdown a user typed into cards.
///
/// Basic card: front, a line containing only `---`, then back.
/// Cloze: wrap anything in `{{…}}`; each one becomes its own card. `{{c1::…}}` numbers
/// them by hand (same number = hidden together) and `{{…::hint}}` adds a hint.
public enum NoteParser {
    public static let separator = "---"

    /// Splits at the first line that is exactly `---`. Lines inside code fences don't count.
    public static func split(_ text: String) -> (front: String, back: String?) {
        let lines = text.components(separatedBy: "\n")
        var inFence = false
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, trimmed == separator, index > 0 {
                let front = lines[..<index].joined(separator: "\n")
                let back = lines[(index + 1)...].joined(separator: "\n")
                return (front.trimmed, back.trimmed)
            }
        }
        return (text.trimmed, nil)
    }

    /// The cards this note makes. Empty means the text isn't a complete card yet.
    public static func faces(_ text: String) -> [CardFace] {
        let (front, back) = split(text)
        guard !front.isEmpty else { return [] }

        let clozes = clozes(in: front)
        if !clozes.isEmpty {
            let numbers = Array(Set(clozes.map(\.number))).sorted()
            return numbers.map { number in
                var answer = render(front, clozes, target: number, reveal: true)
                if let back, !back.isEmpty { answer += "\n\n" + back }
                return CardFace(
                    ordinal: number,
                    front: render(front, clozes, target: number, reveal: false),
                    back: answer,
                    isCloze: true
                )
            }
        }

        guard let back, !back.isEmpty else { return [] }
        return [CardFace(ordinal: 0, front: front, back: back, isCloze: false)]
    }

    /// One-line title and subtitle for showing a note in a list.
    public static func summary(_ text: String) -> (title: String, subtitle: String) {
        let (front, back) = split(text)
        let found = clozes(in: front)
        let plain = found.isEmpty ? front : render(front, found, target: nil, reveal: true)
        return (firstLine(plain), firstLine(back ?? ""))
    }

    // MARK: - Cloze

    struct Cloze {
        var range: Range<String.Index>
        var number: Int
        var text: String
        var hint: String?
    }

    private static let clozePattern = try! NSRegularExpression(
        pattern: #"\{\{(?:c(\d+)::)?(.+?)(?:::(.+?))?\}\}"#,
        options: [.dotMatchesLineSeparators]
    )

    static func clozes(in text: String) -> [Cloze] {
        let matches = clozePattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var unnumbered = 0
        return matches.compactMap { match in
            guard let range = Range(match.range, in: text),
                  let body = Range(match.range(at: 2), in: text) else { return nil }
            let number: Int
            if let explicit = Range(match.range(at: 1), in: text), let value = Int(text[explicit]) {
                number = value
            } else {
                unnumbered += 1
                number = unnumbered
            }
            let hint = Range(match.range(at: 3), in: text).map { String(text[$0]) }
            return Cloze(range: range, number: number, text: String(text[body]), hint: hint)
        }
    }

    /// Replaces every cloze marker. The target is hidden (or bolded when revealed);
    /// the others show as plain text.
    private static func render(_ text: String, _ clozes: [Cloze], target: Int?, reveal: Bool) -> String {
        var result = text
        for cloze in clozes.reversed() {
            let replacement: String
            if cloze.number != target {
                replacement = cloze.text
            } else if reveal {
                replacement = "**\(cloze.text.trimmed)**"
            } else {
                replacement = "**[\(cloze.hint?.trimmed ?? "...")]**"
            }
            result.replaceSubrange(cloze.range, with: replacement)
        }
        return result
    }

    private static func firstLine(_ text: String) -> String {
        for line in text.components(separatedBy: "\n") {
            var candidate = line.trimmed
            while let first = candidate.first, "#>".contains(first) { candidate.removeFirst() }
            candidate = candidate.trimmed
            if !candidate.isEmpty, !candidate.hasPrefix("```") { return candidate }
        }
        return ""
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
