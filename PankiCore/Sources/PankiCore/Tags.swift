import Foundation

/// Tags are written the way Obsidian writes them: `#biology`, nested as
/// `#biology/immunology`. In a card's file they sit together on the last line.
///
/// Here a tag is its path without the `#`, such as "biology/immunology".
public enum Tags {
    /// Cleans up something typed as a tag: drops a leading `#`, turns `:` and `::` into
    /// `/`, and removes what a tag can't contain. Nil if nothing usable is left.
    public static func normalize(_ input: String) -> String? {
        var text = input.trimmed
        while text.hasPrefix("#") { text.removeFirst() }
        let segments = text
            .replacingOccurrences(of: ":", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { segment in String(segment.filter(isTagCharacter)) }
            .filter { !$0.isEmpty }
        let tag = segments.joined(separator: "/")
        // A tag needs something that isn't a digit, or `#123` would be a tag.
        guard tag.contains(where: { !$0.isNumber && $0 != "/" }) else { return nil }
        return tag
    }

    private static func isTagCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "-"
    }

    /// The tags on a line that holds nothing but tags, or nil if the line is anything else.
    static func parseLine(_ line: String) -> [String]? {
        let words = line.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        var tags: [String] = []
        for word in words {
            // A word such as "#fff;" or "#1" is not a tag, so the line is ordinary text.
            guard word.hasPrefix("#"),
                  word.dropFirst().allSatisfy({ isTagCharacter($0) || $0 == "/" || $0 == ":" }),
                  let tag = normalize(String(word))
            else { return nil }
            if !tags.contains(tag) { tags.append(tag) }
        }
        return tags
    }

    /// The line that stores these tags in a file.
    static func line(_ tags: [String]) -> String {
        unique(tags).map { "#\($0)" }.joined(separator: " ")
    }

    /// Normalised, without repeats, in the order given.
    public static func unique(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.compactMap(normalize).filter { seen.insert($0.lowercased()).inserted }
    }

    /// Every tag in `tags` together with the tags it is nested in: "a/b/c" also gives
    /// "a" and "a/b".
    public static func withAncestors(_ tags: [String]) -> [String] {
        var all = Set<String>()
        for tag in tags {
            let segments = tag.split(separator: "/")
            for count in 1...max(segments.count, 1) where count <= segments.count {
                all.insert(segments.prefix(count).joined(separator: "/"))
            }
        }
        return all.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Known tags that match what has been typed so far, best first. Typing matches the
    /// start of a tag or the start of any level inside it, so "imm" finds
    /// "biology/immunology".
    public static func completions(for typed: String, known: [String], excluding: [String] = []) -> [String] {
        let query = (normalize(typed) ?? "").lowercased()
        guard !query.isEmpty else { return [] }
        let excluded = Set(excluding.map { $0.lowercased() })

        func rank(_ tag: String) -> Int? {
            let lower = tag.lowercased()
            if lower == query { return 0 }
            if lower.hasPrefix(query) { return 1 }
            let segments = lower.split(separator: "/")
            if segments.last?.hasPrefix(query) == true { return 2 }
            if segments.contains(where: { $0.hasPrefix(query) }) { return 3 }
            // A typed path may start part-way down: "immunology/b" in "biology/immunology/b-cells".
            if query.contains("/"), lower.contains("/" + query) { return 3 }
            return nil
        }

        return known
            .filter { !excluded.contains($0.lowercased()) }
            .compactMap { tag in rank(tag).map { (tag, $0) } }
            .sorted { ($0.1, $0.0.count, $0.0.lowercased()) < ($1.1, $1.0.count, $1.0.lowercased()) }
            .map(\.0)
    }

    /// The part of `tag` that matches what was typed, for showing it in bold: the start of
    /// the tag if it begins that way, otherwise the start of the level that does.
    public static func matchRange(of typed: String, in tag: String) -> Range<String.Index>? {
        guard let query = normalize(typed), !query.isEmpty else { return nil }
        let options: String.CompareOptions = [.caseInsensitive, .anchored]
        if let range = tag.range(of: query, options: options) { return range }
        var start = tag.startIndex
        while let slash = tag[start...].firstIndex(of: "/") {
            start = tag.index(after: slash)
            if let range = tag.range(of: query, options: options, range: start..<tag.endIndex) { return range }
        }
        return nil
    }

    /// The tag that typed text stands for. Something that names the last level of exactly
    /// one known tag becomes that tag ("immunology" becomes "biology/immunology");
    /// anything else is taken as typed, which is how new tags are made.
    public static func resolve(_ typed: String, known: [String]) -> String? {
        guard let tag = normalize(typed) else { return nil }
        let lower = tag.lowercased()
        if let exact = known.first(where: { $0.lowercased() == lower }) { return exact }
        let nested = known.filter { $0.lowercased().hasSuffix("/" + lower) }
        return nested.count == 1 ? nested[0] : tag
    }
}
