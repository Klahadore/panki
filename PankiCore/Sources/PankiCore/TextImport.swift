import Foundation

/// Reads Anki's "Notes in Plain Text" export (and ordinary CSV/TSV files) into panki notes.
/// The first column becomes the front and the second the back. Anki cloze notes
/// (`{{c1::…}}`) carry over as they are.
public enum TextImport {
    public static func notes(from contents: String) -> [String] {
        var separator: Character?
        var skippedColumns = Set<Int>()
        var body: [Substring] = []

        // Anki writes settings as leading "#key:value" lines.
        var lines = contents.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: false)[...]
        while let line = lines.first, line.hasPrefix("#") {
            lines = lines.dropFirst()
            let parts = line.dropFirst().split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            let value = parts[1].trimmed
            switch key {
            case "separator":
                separator = separatorNamed(value)
            case "notetype column", "deck column", "tags column", "guid column":
                if let column = Int(value) { skippedColumns.insert(column - 1) }
            default:
                break
            }
        }
        body = Array(lines)
        let text = body.joined(separator: "\n")
        let delimiter = separator ?? (text.contains("\t") ? "\t" : ",")

        return rows(in: text, separator: delimiter).compactMap { row in
            let fields = row.enumerated()
                .filter { !skippedColumns.contains($0.offset) }
                .map { markdown(fromHTML: $0.element) }
            guard let front = fields.first, !front.isEmpty else { return nil }
            let back = fields.dropFirst().first { !$0.isEmpty } ?? ""
            let note = back.isEmpty ? front : "\(front)\n\(NoteParser.separator)\n\(back)"
            return NoteParser.faces(note).isEmpty ? nil : note
        }
    }

    /// Splits delimited text into rows of fields, honouring double-quoted fields that
    /// contain separators, newlines or doubled quotes.
    static func rows(in text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var atFieldStart = true
        var iterator = text.makeIterator()
        var pending = iterator.next()

        func endRow() {
            row.append(field)
            if row.contains(where: { !$0.trimmed.isEmpty }) { rows.append(row) }
            row = []
            field = ""
            atFieldStart = true
        }

        while let character = pending {
            pending = iterator.next()
            if quoted {
                if character == "\"" {
                    if pending == "\"" {
                        field.append("\"")
                        pending = iterator.next()
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"", atFieldStart {
                quoted = true
                atFieldStart = false
            } else if character == separator {
                row.append(field)
                field = ""
                atFieldStart = true
            } else if character == "\n" {
                endRow()
            } else {
                field.append(character)
                atFieldStart = false
            }
        }
        endRow()
        return rows
    }

    /// Anki fields are HTML. Keep the simple formatting as markdown and drop the rest.
    static func markdown(fromHTML html: String) -> String {
        var text = html
        let replacements: [(String, String)] = [
            (#"<br\s*/?>"#, "\n"),
            (#"</(div|p|li|tr|h[1-6])>"#, "\n"),
            (#"<li[^>]*>"#, "- "),
            (#"</?(b|strong)(\s[^>]*)?>"#, "**"),
            (#"</?(i|em)(\s[^>]*)?>"#, "*"),
            (#"</?code(\s[^>]*)?>"#, "`"),
            (#"<img[^>]*src="([^"]*)"[^>]*>"#, "![]($1)"),
            (#"<[^>]+>"#, ""),
        ]
        for (pattern, replacement) in replacements {
            text = text.replacingOccurrences(
                of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        // "&amp;" goes last so that "&amp;lt;" ends up as the literal text "&lt;".
        let entities = [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&"),
        ]
        for (entity, character) in entities {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmed
    }

    private static func separatorNamed(_ name: String) -> Character? {
        switch name.lowercased() {
        case "tab": "\t"
        case "comma": ","
        case "semicolon": ";"
        case "pipe": "|"
        case "space": " "
        case "colon": ":"
        default: name.count == 1 ? name.first : nil
        }
    }
}
