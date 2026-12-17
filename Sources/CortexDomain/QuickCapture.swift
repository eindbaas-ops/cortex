import Foundation

/// Parses a single burst of text into a record, so capture never requires filling in a form.
///
///     "Grid congestion tender Rijkswaterstaat #energy #tender !2 due:2027-01-15"
///     "idea: subscription model for asset inspections #ventures"
///     "action: call Dana about pilot\nShe mentioned budget in Q2"
///
/// - An optional `kind:` prefix sets the kind (`theory:`, `q:`, `hyp:`, `quote:`, `source:` …); otherwise `.note`.
/// - A bare URL becomes a `.weblink`.
/// - `#tag` tokens become tags. `!1`–`!3` sets priority. `due:YYYY-MM-DD` sets a due date.
/// - The first line is the title, the remainder the body.
public enum QuickCapture {
    public static func parse(_ input: String, defaultKind: RecordKind = .note) -> Record? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        var kind = defaultKind
        if let colon = text.firstIndex(of: ":"),
           text.distance(from: text.startIndex, to: colon) <= 20 {
            let prefix = String(text[..<colon])
            if !prefix.contains("\n"), let k = RecordKind(loose: prefix) {
                kind = k
                text = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }

        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        var titleLine = String(lines.first ?? "")
        let body = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

        var tags: [String] = []
        var priority = 0
        var due: Date?
        var kept: [String] = []
        for token in titleLine.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            if token.hasPrefix("#"), token.count > 1 {
                tags.append(String(token.dropFirst()))
            } else if token.count == 2, token.hasPrefix("!"), let p = Int(token.dropFirst()), (0...3).contains(p) {
                priority = p
            } else if token.lowercased().hasPrefix("due:"), let d = parseDate(String(token.dropFirst(4))) {
                due = d
            } else {
                kept.append(token)
            }
        }
        titleLine = kept.joined(separator: " ")
        tags += inlineTags(in: body)

        if titleLine.isEmpty { titleLine = body.isEmpty ? "Untitled" : String(body.prefix(60)) }
        var fields: [String: String] = [:]
        // A bare URL becomes a link to process later.
        if !titleLine.contains(" "), let url = URL(string: titleLine), url.scheme == "http" || url.scheme == "https" {
            if kind == defaultKind { kind = .weblink }
            fields["url"] = titleLine
            titleLine = url.host.map { $0 + url.path } ?? titleLine
        }
        return Record(kind: kind, title: titleLine, body: body, priority: priority, dueDate: due, fields: fields, tags: tags)
    }

    /// `#tags` that appear as whole words in free text (Obsidian-style).
    public static func inlineTags(in text: String) -> [String] {
        var result: [String] = []
        var inCode = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inCode.toggle(); continue }
            if inCode || line.hasPrefix("#") && (line.hasPrefix("# ") || line.hasPrefix("##")) { continue }
            for word in line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == "(" || $0 == ")" }) {
                guard word.hasPrefix("#"), word.count > 1 else { continue }
                let tag = word.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: ".;:!?"))
                if let first = tag.first, first.isLetter, tag.allSatisfy({ $0.isLetter || $0.isNumber || "-_/".contains($0) }) {
                    result.append(tag)
                }
            }
        }
        return result
    }

    public static func parseDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }
}
