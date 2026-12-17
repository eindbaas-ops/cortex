import CortexDomain
import CortexStore
import Foundation

/// A manuscript resolved against the library: citations formatted, bibliography built,
/// figures located, private comments removed.
public struct RenderedManuscript: Sendable {
    public var title: String
    public var subtitle: String
    public var abstract: String
    public var byline: String
    /// Article body as HTML (without title block or references).
    public var bodyHTML: String
    /// Markdown with citations resolved to author-date text and a References section appended.
    public var resolvedMarkdown: String
    public var bibliography: [BibEntry]
    public var citedSourceIDs: [RecordID]
    /// Citation keys that match no source in the library.
    public var unresolvedKeys: [String]
    /// Cited sources whose metadata has not been verified by a person.
    public var unverifiedSources: [Record]
    public var figures: [Attachment]
    /// Image targets that point at nothing (or at an attachment of another record).
    public var missingFigures: [String]
    public var headings: [MarkdownHTML.Heading]
    public var wordCount: Int
}

public struct ManuscriptRenderer {
    public let store: RecordStore
    /// Maps an attachment to the `src` used in HTML. Default: a `media/<filename>` path.
    public var mediaURL: (Attachment) -> String = { "media/\($0.filename)" }

    public init(store: RecordStore) { self.store = store }

    public func render(_ manuscript: Record) throws -> RenderedManuscript {
        try render(recordID: manuscript.id, title: manuscript.title, body: manuscript.body, fields: manuscript.fields)
    }

    public func render(_ revision: Revision) throws -> RenderedManuscript {
        try render(recordID: revision.recordID, title: revision.title, body: revision.body, fields: revision.fields)
    }

    public func render(recordID: RecordID, title: String, body: String, fields: [String: String]) throws -> RenderedManuscript {
        let text = WordCount.stripPrivate(body)
        let groups = Citations.parse(text)

        // Resolve each cited key once.
        var sources: [String: Record] = [:]
        var unresolved: [String] = []
        for key in Citations.keys(in: text) {
            if let s = try store.source(citekey: key) { sources[key.lowercased()] = s } else { unresolved.append(key) }
        }

        // Replace citations and wikilinks with numbered placeholders, rendered after escaping.
        var placeholders: [String] = []
        var plainReplacements: [String] = []
        var prepared = ""
        var cursor = text.startIndex
        for g in groups {
            prepared += text[cursor..<g.range.lowerBound]
            let parts = g.refs.map { ref -> (html: String, plain: String) in
                guard let s = sources[ref.key.lowercased()] else {
                    return ("<span class=\"citation-missing\">@\(escape(ref.key))?</span>", "@\(ref.key)?")
                }
                let t = Bibliography.inline(s, locator: ref.locator)
                return ("<a href=\"#ref-\(escape(MarkdownHTML.slug(ref.key)))\">\(escape(t))</a>", t)
            }
            placeholders.append("<span class=\"citation\">(\(parts.map(\.html).joined(separator: "; ")))</span>")
            plainReplacements.append("(\(parts.map(\.plain).joined(separator: "; ")))")
            prepared += "\u{27E6}\(placeholders.count - 1)\u{27E7}"
            cursor = g.range.upperBound
        }
        prepared += text[cursor...]
        // [[Record]] and [[Record|label]] links point into the private workspace: keep only the label.
        prepared = prepared.replacingOccurrences(of: #"\[\[([^\]|]+)\|([^\]]+)\]\]"#, with: "$2", options: .regularExpression)
            .replacingOccurrences(of: #"\[\[([^\]]+)\]\]"#, with: "$1", options: .regularExpression)

        // Figures: only images attached to this manuscript may appear.
        let own = Dictionary(uniqueKeysWithValues: try store.attachments(of: recordID).map { ($0.id, $0) })
        var figures: [Attachment] = []
        var missing: [String] = []
        var md = MarkdownHTML()
        md.placeholder = { placeholders.indices.contains($0) ? placeholders[$0] : "" }
        md.imageSource = { target in
            if target.hasPrefix("attachment:"), let a = own[String(target.dropFirst("attachment:".count))], a.isImage {
                if !figures.contains(a) { figures.append(a) }
                return mediaURL(a)
            }
            if !missing.contains(target) { missing.append(target) }
            return nil
        }
        let bodyHTML = md.render(prepared)

        let cited = Citations.keys(in: text).compactMap { sources[$0.lowercased()] }
        let bibliography = Bibliography.sorted(cited.map(Bibliography.entry))

        var resolved = prepared
        for (n, p) in plainReplacements.enumerated() {
            resolved = resolved.replacingOccurrences(of: "\u{27E6}\(n)\u{27E7}", with: p)
        }
        if !bibliography.isEmpty {
            resolved += "\n\n## References\n\n" + bibliography.map(\.formatted).joined(separator: "\n\n") + "\n"
        }

        return RenderedManuscript(
            title: title, subtitle: fields["subtitle"] ?? "", abstract: fields["abstract"] ?? "",
            byline: fields["byline"] ?? "", bodyHTML: bodyHTML, resolvedMarkdown: resolved,
            bibliography: bibliography, citedSourceIDs: cited.map(\.id), unresolvedKeys: unresolved,
            unverifiedSources: cited.filter { !$0.verified }, figures: figures, missingFigures: missing,
            headings: md.headings, wordCount: WordCount.count(body)
        )
    }
}

/// Outline of a manuscript for navigation: headings with their character offset in the source.
public struct OutlineItem: Identifiable, Hashable, Sendable {
    public var id: Int { offset }
    public var level: Int
    public var title: String
    public var offset: Int
    public var words: Int
}

public enum Outline {
    public static func items(_ markdown: String) -> [OutlineItem] {
        var items: [OutlineItem] = []
        var offset = 0
        var inCode = false
        var sectionText = ""
        for line in markdown.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { inCode.toggle() }
            if !inCode, let (level, title) = MarkdownHTML.heading(t) {
                if !items.isEmpty { items[items.count - 1].words = WordCount.count(sectionText) }
                sectionText = ""
                items.append(OutlineItem(level: level, title: title, offset: offset, words: 0))
            } else {
                sectionText += line + "\n"
            }
            offset += (line as NSString).length + 1
        }
        if !items.isEmpty { items[items.count - 1].words = WordCount.count(sectionText) }
        return items
    }
}

/// Line-based comparison of two texts.
public enum TextDiff {
    public enum Change: Hashable, Sendable { case same, added, removed }

    public struct Line: Hashable, Sendable, Identifiable {
        public var id: Int
        public var change: Change
        public var text: String
    }

    public static func lines(from old: String, to new: String) -> [Line] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        let diff = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for c in diff {
            switch c {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var result: [Line] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                result.append(Line(id: result.count, change: .removed, text: a[i])); i += 1
            } else if j < b.count, inserted.contains(j) {
                result.append(Line(id: result.count, change: .added, text: b[j])); j += 1
            } else {
                if j < b.count { result.append(Line(id: result.count, change: .same, text: b[j])) }
                i += 1; j += 1
            }
        }
        return result
    }

    public static func summary(_ lines: [Line]) -> (added: Int, removed: Int) {
        (lines.filter { $0.change == .added }.count, lines.filter { $0.change == .removed }.count)
    }
}
