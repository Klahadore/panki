import Foundation

/// Reads the tags used in an Obsidian vault, so that cards can reuse them.
///
/// Obsidian finds tags in two places: `#tag` written in a note's text, and a `tags:`
/// entry in its YAML front matter. This reads both, from plain files; it doesn't need
/// Obsidian to be running.
public enum ObsidianTags {
    /// Every tag used in the markdown files under `folder`, A to Z.
    public static func scan(_ folder: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var found: [String] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "md" {
            // Notes are small; anything huge is not worth holding up the scan for.
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= 2_000_000, let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            found.append(contentsOf: tags(in: text))
        }
        return Tags.unique(found).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The tags in one note.
    public static func tags(in text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        var found: [String] = []

        if lines.first?.trimmed == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmed == "---" }) {
            found = frontMatterTags(Array(lines[1..<end]))
            lines = Array(lines[(end + 1)...])
        }

        var inFence = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if !inFence { found.append(contentsOf: inlineTags(line)) }
        }
        return Tags.unique(found)
    }

    // `#` at the start of a line or after a space or opening punctuation, then tag characters.
    private static let pattern = try? NSRegularExpression(pattern: #"(?:^|(?<=[\s(\[{>,;]))#([\p{L}\p{N}_/-]+)"#)

    private static func inlineTags(_ line: String) -> [String] {
        guard line.contains("#"), let pattern else { return [] }
        // Text in `code` is not a tag.
        let visible = line.split(separator: "`", omittingEmptySubsequences: false)
            .enumerated().filter { $0.offset % 2 == 0 }.map { String($0.element) }.joined(separator: " ")
        let string = visible as NSString
        return pattern.matches(in: visible, range: NSRange(location: 0, length: string.length))
            .compactMap { Tags.normalize(string.substring(with: $0.range(at: 1))) }
    }

    /// `tags: [a, b]`, `tags: a, b`, or `tags:` followed by `- a` lines. `tag:` works too.
    private static func frontMatterTags(_ lines: [String]) -> [String] {
        var found: [String] = []
        var inList = false
        for line in lines {
            let trimmed = line.trimmed
            if inList {
                if trimmed.hasPrefix("-") {
                    found.append(String(trimmed.dropFirst()))
                    continue
                }
                inList = false
            }
            let lower = trimmed.lowercased()
            guard let key = ["tags:", "tag:"].first(where: lower.hasPrefix) else { continue }
            let value = String(trimmed.dropFirst(key.count)).trimmed
            if value.isEmpty {
                inList = true
            } else {
                found.append(contentsOf: value
                    .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                    .split(whereSeparator: { $0 == "," || $0 == " " })
                    .map(String.init))
            }
        }
        return found.compactMap { Tags.normalize($0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))) }
    }
}
