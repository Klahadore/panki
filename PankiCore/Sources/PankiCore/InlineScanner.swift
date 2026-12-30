import Foundation

/// Finds the stretches of a string that are code or math, so that markdown and cloze
/// handling can leave their insides alone.
///
/// Math: `$…$` and `\(…\)` inline; `$$…$$` and `\[…\]` display. A `$` only opens math when
/// the next character isn't a space, and only closes it when the previous character isn't
/// a space and the next isn't a digit, so "$5 and $10" stays text. `\$` is a literal dollar.
enum InlineScanner {
    enum Kind: Equatable {
        case code
        case math(display: Bool)
    }

    struct Span: Equatable {
        var kind: Kind
        /// The whole span including its delimiters.
        var range: Range<String.Index>
        /// What is between the delimiters.
        var content: Range<String.Index>
    }

    static func spans(in text: String) -> [Span] {
        var spans: [Span] = []
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]
            let rest = text[index...]

            if character == "\\" {
                if rest.hasPrefix("\\("), let span = delimited(text, from: index, open: "\\(", close: "\\)", display: false) {
                    spans.append(span)
                    index = span.range.upperBound
                } else if rest.hasPrefix("\\["), let span = delimited(text, from: index, open: "\\[", close: "\\]", display: true) {
                    spans.append(span)
                    index = span.range.upperBound
                } else {
                    // An escape: skip the escaped character too.
                    index = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                }
            } else if character == "`" {
                if let span = code(text, from: index) {
                    spans.append(span)
                    index = span.range.upperBound
                } else {
                    index = rest.firstIndex { $0 != "`" } ?? text.endIndex
                }
            } else if character == "$" {
                if rest.hasPrefix("$$") {
                    if let span = delimited(text, from: index, open: "$$", close: "$$", display: true) {
                        spans.append(span)
                        index = span.range.upperBound
                    } else {
                        index = text.index(index, offsetBy: 2)
                    }
                } else if let span = inlineDollar(text, from: index) {
                    spans.append(span)
                    index = span.range.upperBound
                } else {
                    index = text.index(after: index)
                }
            } else {
                index = text.index(after: index)
            }
        }
        return spans
    }

    private static func delimited(
        _ text: String, from start: String.Index, open: String, close: String, display: Bool
    ) -> Span? {
        let contentStart = text.index(start, offsetBy: open.count)
        guard let closing = text.range(of: close, range: contentStart..<text.endIndex),
              closing.lowerBound > contentStart else { return nil }
        return Span(
            kind: .math(display: display), range: start..<closing.upperBound,
            content: contentStart..<closing.lowerBound)
    }

    private static func inlineDollar(_ text: String, from start: String.Index) -> Span? {
        let contentStart = text.index(after: start)
        guard contentStart < text.endIndex, !text[contentStart].isWhitespace else { return nil }
        var index = contentStart
        var previous: Character = "$"
        while index < text.endIndex {
            let character = text[index]
            if character == "\\" {
                previous = character
                index = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                continue
            }
            if character == "\n", previous == "\n" { return nil }
            if character == "$" {
                let next = text.index(after: index)
                let followedByDigit = next < text.endIndex && text[next].isNumber
                if index > contentStart, !previous.isWhitespace, !followedByDigit {
                    return Span(kind: .math(display: false), range: start..<next, content: contentStart..<index)
                }
                return nil
            }
            previous = character
            index = text.index(after: index)
        }
        return nil
    }

    /// A code span opens with a run of backticks and closes with a run of the same length.
    private static func code(_ text: String, from start: String.Index) -> Span? {
        let afterTicks = text[start...].firstIndex { $0 != "`" } ?? text.endIndex
        let length = text.distance(from: start, to: afterTicks)
        var index = afterTicks
        while let tick = text[index...].firstIndex(of: "`") {
            let end = text[tick...].firstIndex { $0 != "`" } ?? text.endIndex
            if text.distance(from: tick, to: end) == length {
                return Span(kind: .code, range: start..<end, content: afterTicks..<tick)
            }
            index = end
        }
        return nil
    }
}
