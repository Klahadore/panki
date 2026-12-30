import Foundation

/// Editor behaviour for brackets, quotes and the `$` around LaTeX: typing an opener adds its closer, typing a
/// closer that is already there steps over it, and deleting an opener takes its empty
/// closer with it. So `{{` gives `{{}}` with the cursor in the middle, and `}}` leaves.
/// A second `$` inside an empty `$$` makes `$$$$`, for display math.
///
/// Ranges are in UTF-16 units, as text views use.
public enum AutoPair {
    /// A change to make instead of the plain keystroke.
    public struct Edit: Equatable, Sendable {
        /// The text to replace.
        public var range: NSRange
        public var replacement: String
        /// Where the selection goes afterwards.
        public var selection: NSRange
    }

    static let closers: [Character: Character] = ["{": "}", "(": ")", "[": "]", "\"": "\"", "'": "'", "$": "$"]

    private static func isQuote(_ character: Character) -> Bool { character == "\"" || character == "'" }
    private static func isWord(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }

    /// What typing `typed` over `selection` should do, or nil for the ordinary behaviour.
    public static func typing(_ typed: String, in text: String, selection: NSRange) -> Edit? {
        guard typed.count == 1, let character = typed.first else { return nil }
        let string = text as NSString
        guard selection.location != NSNotFound, NSMaxRange(selection) <= string.length else { return nil }
        let before = self.character(in: string, endingAt: selection.location)
        let after = self.character(in: string, startingAt: NSMaxRange(selection))
        let stepOver = Edit(
            range: NSRange(location: selection.location, length: 0), replacement: "",
            selection: NSRange(location: selection.location + 1, length: 0))

        if let closer = closers[character] {
            if selection.length > 0 {
                // Wrap what is selected, and keep it selected.
                let selected = string.substring(with: selection)
                return Edit(
                    range: selection, replacement: typed + selected + String(closer),
                    selection: NSRange(location: selection.location + 1, length: selection.length))
            }
            if character == "$" {
                let math = dollars(in: string, before: selection.location)
                if math.insidePair {
                    // Between two `$`: if they close display math, leave it; if they are
                    // an empty pair, a second one starts display math, `$$|$$`.
                    if math.count % 2 == 1 { return stepOver }
                    return Edit(
                        range: selection, replacement: "$$",
                        selection: NSRange(location: selection.location + 1, length: 0))
                }
                // Math is already open here, so this one closes it.
                if math.count % 2 == 1 { return after == "$" ? stepOver : nil }
            }
            if isQuote(character) {
                if after == character { return stepOver }
                // An apostrophe, or the end of a quotation typed by hand.
                if isWord(before) { return nil }
            }
            // Don't put a closer in front of a word the bracket is being added to.
            if isWord(after) { return nil }
            return Edit(
                range: selection, replacement: typed + String(closer),
                selection: NSRange(location: selection.location + 1, length: 0))
        }

        if closers.values.contains(character), selection.length == 0, after == character {
            return stepOver
        }
        return nil
    }

    /// What Delete should do with the cursor between an empty pair, or nil for the
    /// ordinary behaviour.
    public static func deletingBackward(in text: String, selection: NSRange) -> Edit? {
        let string = text as NSString
        guard selection.length == 0, selection.location != NSNotFound, selection.location <= string.length,
              let before = character(in: string, endingAt: selection.location),
              let after = character(in: string, startingAt: selection.location),
              closers[before] == after
        else { return nil }
        return Edit(
            range: NSRange(location: selection.location - 1, length: 2), replacement: "",
            selection: NSRange(location: selection.location - 1, length: 0))
    }

    /// Counts the math delimiters before `location`, taking `$$` as one and skipping `\$`.
    /// `insidePair` is true when `location` is in the middle of a `$$`.
    private static func dollars(in string: NSString, before location: Int) -> (count: Int, insidePair: Bool) {
        let dollar: unichar = 0x24, backslash: unichar = 0x5C
        var count = 0
        var index = 0
        while index < location {
            let unit = string.character(at: index)
            if unit == backslash {
                index += 2
            } else if unit == dollar {
                if index + 1 < string.length, string.character(at: index + 1) == dollar {
                    if index + 1 == location { return (count, true) }
                    index += 2
                } else {
                    index += 1
                }
                count += 1
            } else {
                index += 1
            }
        }
        return (count, false)
    }

    private static func character(in string: NSString, startingAt location: Int) -> Character? {
        guard location < string.length else { return nil }
        return string.substring(with: string.rangeOfComposedCharacterSequence(at: location)).first
    }

    private static func character(in string: NSString, endingAt location: Int) -> Character? {
        guard location > 0, location <= string.length else { return nil }
        return string.substring(with: string.rangeOfComposedCharacterSequence(at: location - 1)).first
    }
}
