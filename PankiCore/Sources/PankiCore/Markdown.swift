import Foundation

/// A run of inline markdown with its math lifted out.
///
/// `markdown` is ordinary inline markdown in which each formula has been replaced by a
/// single placeholder character, so emphasis can still span a formula. Use
/// `mathIndex(of:)` to turn a placeholder back into an index into `math`.
public struct InlineContent: Hashable, Sendable {
    public struct Math: Hashable, Sendable {
        public var latex: String
        public var display: Bool
    }

    public var markdown: String
    public var math: [Math]

    public init(_ text: String) {
        var markdown = ""
        var math: [Math] = []
        var cursor = text.startIndex
        for span in InlineScanner.spans(in: text) {
            guard case .math(let display) = span.kind, math.count < Self.placeholderLimit else { continue }
            markdown += text[cursor..<span.range.lowerBound]
            markdown.append(Self.placeholder(math.count))
            math.append(Math(latex: String(text[span.content]).trimmed, display: display))
            cursor = span.range.upperBound
        }
        markdown += text[cursor...]
        self.markdown = markdown
        self.math = math
    }

    // Placeholders live in the Unicode private use area.
    private static let placeholderBase: UInt32 = 0xE000
    private static let placeholderLimit = 0x1900

    public static func placeholder(_ index: Int) -> Character {
        Character(Unicode.Scalar(placeholderBase + UInt32(index))!)
    }

    public static func mathIndex(of character: Character) -> Int? {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first,
              scalar.value >= placeholderBase, scalar.value < placeholderBase + UInt32(placeholderLimit)
        else { return nil }
        return Int(scalar.value - placeholderBase)
    }
}

public indirect enum MarkdownBlock: Hashable, Sendable {
    case heading(level: Int, InlineContent)
    case paragraph(InlineContent)
    case code(language: String?, String)
    case math(String)
    case quote([MarkdownBlock])
    case list(ordered: Bool, start: Int, items: [[MarkdownBlock]])
    case table(header: [InlineContent], rows: [[InlineContent]])
    case image(alt: String, source: String)
    case rule
}

/// A small markdown parser covering what flashcards use: headings, paragraphs, lists,
/// quotes, code, tables, images, rules and LaTeX math.
public enum Markdown {
    public static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
            .components(separatedBy: "\n")
        return parse(lines[...], depth: 0)
    }

    private static let maxDepth = 12

    private static func parse(_ lines: ArraySlice<String>, depth: Int) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var index = lines.startIndex

        while index < lines.endIndex {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
            } else if let fence = fenceMarker(trimmed) {
                let language = String(trimmed.dropFirst(fence.count)).trimmed
                var body: [String] = []
                index += 1
                while index < lines.endIndex,
                      !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    body.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(language: language.isEmpty ? nil : language, body.joined(separator: "\n")))
            } else if let (math, next) = mathBlock(lines, at: index) {
                blocks.append(.math(math))
                index = next
            } else if let heading = heading(trimmed) {
                blocks.append(heading)
                index += 1
            } else if isRule(trimmed) {
                blocks.append(.rule)
                index += 1
            } else if trimmed.hasPrefix(">"), depth < maxDepth {
                var body: [String] = []
                while index < lines.endIndex {
                    let quoted = lines[index].trimmingCharacters(in: .whitespaces)
                    guard quoted.hasPrefix(">") else { break }
                    var content = quoted.dropFirst()
                    if content.hasPrefix(" ") { content = content.dropFirst() }
                    body.append(String(content))
                    index += 1
                }
                blocks.append(.quote(parse(body[...], depth: depth + 1)))
            } else if let marker = listMarker(line), depth < maxDepth {
                let (list, next) = list(lines, at: index, first: marker, depth: depth)
                blocks.append(list)
                index = next
            } else if let image = image(trimmed) {
                blocks.append(image)
                index += 1
            } else if let (table, next) = table(lines, at: index) {
                blocks.append(table)
                index = next
            } else {
                var body = [trimmed]
                index += 1
                while index < lines.endIndex, !startsNewBlock(lines, at: index) {
                    body.append(lines[index].trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                blocks.append(.paragraph(InlineContent(body.joined(separator: "\n"))))
            }
        }
        return blocks
    }

    // MARK: - Block recognisers

    private static func startsNewBlock(_ lines: ArraySlice<String>, at index: Int) -> Bool {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty
            || fenceMarker(trimmed) != nil
            || heading(trimmed) != nil
            || isRule(trimmed)
            || trimmed.hasPrefix(">")
            || trimmed.hasPrefix("$$")
            || trimmed.hasPrefix("\\[")
            || listMarker(lines[index]) != nil
            || image(trimmed) != nil
    }

    private static func fenceMarker(_ trimmed: String) -> String? {
        for marker in ["```", "~~~"] where trimmed.hasPrefix(marker) { return marker }
        return nil
    }

    private static func heading(_ trimmed: String) -> MarkdownBlock? {
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.first == " " else { return nil }
        return .heading(level: hashes.count, InlineContent(String(rest).trimmed))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func image(_ trimmed: String) -> MarkdownBlock? {
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"),
              let middle = trimmed.range(of: "](") else { return nil }
        let alt = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<middle.lowerBound]
        let source = trimmed[middle.upperBound..<trimmed.index(before: trimmed.endIndex)]
        guard !source.isEmpty, !source.contains(")"), !alt.contains("]") else { return nil }
        return .image(alt: String(alt), source: String(source).trimmed)
    }

    /// Display math on its own lines: `$$ … $$` or `\[ … \]`, on one line or several.
    private static func mathBlock(_ lines: ArraySlice<String>, at start: Int) -> (String, Int)? {
        let first = lines[start].trimmingCharacters(in: .whitespaces)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]")] where first.hasPrefix(open) {
            let afterOpen = String(first.dropFirst(open.count))
            if let closing = afterOpen.range(of: close) {
                // Opened and closed on one line; anything after it means this is a paragraph.
                guard afterOpen[closing.upperBound...].trimmed.isEmpty else { return nil }
                let body = afterOpen[..<closing.lowerBound].trimmed
                return body.isEmpty ? nil : (body, start + 1)
            }
            var body = [afterOpen]
            var index = start + 1
            while index < lines.endIndex {
                let line = lines[index]
                if let closing = line.range(of: close) {
                    guard line[closing.upperBound...].trimmed.isEmpty else { return nil }
                    body.append(String(line[..<closing.lowerBound]))
                    let math = body.joined(separator: "\n").trimmed
                    return math.isEmpty ? nil : (math, index + 1)
                }
                body.append(line)
                index += 1
            }
            return nil
        }
        return nil
    }

    // MARK: - Lists

    private struct ListMarker {
        var indent: Int
        var ordered: Bool
        var number: Int
        /// Column where the item's text starts.
        var contentOffset: Int
    }

    private static func listMarker(_ line: String) -> ListMarker? {
        let indent = line.prefix { $0 == " " }.count
        let rest = line.dropFirst(indent)
        guard let first = rest.first else { return nil }
        if "-*+".contains(first) {
            let after = rest.dropFirst()
            guard after.first == " ", !after.trimmed.isEmpty else { return nil }
            return ListMarker(indent: indent, ordered: false, number: 1, contentOffset: indent + 2)
        }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9, let number = Int(digits) else { return nil }
        let after = rest.dropFirst(digits.count)
        guard let delimiter = after.first, ".)".contains(delimiter),
              after.dropFirst().first == " ", !after.dropFirst().trimmed.isEmpty else { return nil }
        return ListMarker(indent: indent, ordered: true, number: number, contentOffset: indent + digits.count + 2)
    }

    private static func list(
        _ lines: ArraySlice<String>, at start: Int, first: ListMarker, depth: Int
    ) -> (MarkdownBlock, Int) {
        var items: [[MarkdownBlock]] = []
        var index = start

        while index < lines.endIndex, let marker = listMarker(lines[index]),
              marker.ordered == first.ordered, marker.indent < first.indent + 2 {
            var body = [String(lines[index].dropFirst(marker.contentOffset))]
            index += 1
            while index < lines.endIndex {
                let line = lines[index]
                let indent = line.prefix { $0 == " " }.count
                if line.trimmed.isEmpty {
                    // A blank line stays in the item only if indented text follows it.
                    guard let next = lines[index...].first(where: { !$0.trimmed.isEmpty }),
                          next.prefix(while: { $0 == " " }).count >= first.indent + 2 else { break }
                    body.append("")
                } else if indent >= first.indent + 2 {
                    body.append(String(line.dropFirst(min(indent, marker.contentOffset))))
                } else if listMarker(line) != nil || startsNewBlock(lines, at: index) {
                    break
                } else {
                    body.append(line.trimmingCharacters(in: .whitespaces))
                }
                index += 1
            }
            items.append(parse(body[...], depth: depth + 1))
            // Skip blank lines between items of the same list.
            var lookahead = index
            while lookahead < lines.endIndex, lines[lookahead].trimmed.isEmpty { lookahead += 1 }
            if lookahead < lines.endIndex, let next = listMarker(lines[lookahead]),
               next.ordered == first.ordered, next.indent < first.indent + 2 {
                index = lookahead
            }
        }
        return (.list(ordered: first.ordered, start: first.number, items: items), index)
    }

    // MARK: - Tables

    private static func table(_ lines: ArraySlice<String>, at start: Int) -> (MarkdownBlock, Int)? {
        guard lines[start].contains("|"), start + 1 < lines.endIndex else { return nil }
        let header = cells(lines[start])
        let divider = cells(lines[start + 1])
        guard !header.isEmpty, divider.count == header.count, divider.allSatisfy(isDividerCell) else { return nil }

        var rows: [[InlineContent]] = []
        var index = start + 2
        while index < lines.endIndex, lines[index].contains("|"), !lines[index].trimmed.isEmpty {
            var row = cells(lines[index])
            if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
            rows.append(row.prefix(header.count).map(InlineContent.init))
            index += 1
        }
        return (.table(header: header.map(InlineContent.init), rows: rows), index)
    }

    private static func isDividerCell(_ cell: String) -> Bool {
        let dashes = cell.filter { $0 != ":" }
        return !dashes.isEmpty && dashes.allSatisfy { $0 == "-" }
    }

    /// Splits a table row on `|`, ignoring pipes that are escaped or inside code or math.
    private static func cells(_ line: String) -> [String] {
        let protected = InlineScanner.spans(in: line).map(\.range)
        var cells: [String] = []
        var current = ""
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == "\\", line.index(after: index) < line.endIndex, line[line.index(after: index)] == "|" {
                current.append("|")
                index = line.index(index, offsetBy: 2)
                continue
            }
            if character == "|", !protected.contains(where: { $0.contains(index) }) {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
            index = line.index(after: index)
        }
        cells.append(current)
        var trimmed = cells.map(\.trimmed)
        if trimmed.first == "" { trimmed.removeFirst() }
        if trimmed.last == "" { trimmed.removeLast() }
        return trimmed
    }
}
