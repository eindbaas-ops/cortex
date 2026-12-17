import CortexDomain
import CortexStore
import Foundation

extension MarkdownBridge {
    /// True when the folder looks like a Notion export (file names ending in a 32-character page id).
    public static func looksLikeNotion(_ folder: URL) -> Bool {
        markdownFiles(in: folder).prefix(20).contains {
            NotionImporter.splitName($0.deletingPathExtension().lastPathComponent).1.count == 32
        }
    }
}

/// Imports a Notion workspace export ("Markdown & CSV", unzipped).
///
/// Notion writes one `.md` file per page, named `Title <32-hex id>.md`, starting with `# Title`
/// followed by `Property: value` lines. Pages inside a folder named after a parent page are its children.
/// - Kind: from a `Type`, `Kind` or `Category` property (any CORTEX kind, or a source type such as
///   "Book" or "Paper"), else `ImportOptions.defaultKind`.
/// - `Tags` / `Labels` / `Multi-select` become tags; `Status` is kept if the kind knows it;
///   other properties become fields (Authors, Year, DOI, URL…).
/// - Links between exported pages become relationships (child pages are "part of" their parent).
/// Re-importing the same export updates records instead of duplicating them (ids are `notion:<page id>`).
public struct NotionImporter {
    public let store: RecordStore
    public init(store: RecordStore) { self.store = store }

    static let hexSuffix = try! NSRegularExpression(pattern: #"\s+([0-9a-f]{32})$"#)
    static let mdLink = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+?\.md)\)"#)

    struct Page {
        var record: Record
        var notionID: String
        var parentID: String?
        var linkedIDs: [String]
    }

    public func importExport(_ folder: URL, options: MarkdownBridge.ImportOptions = .init()) throws -> MarkdownBridge.ImportReport {
        var report = MarkdownBridge.ImportReport()
        var pages: [Page] = []
        for url in MarkdownBridge.markdownFiles(in: folder) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { report.skipped.append(url.lastPathComponent); continue }
            pages.append(parse(text, url: url, options: options))
        }
        let known = Set(pages.map(\.notionID))
        try store.db.transaction {
            for page in pages {
                if try store.record(page.record.id) != nil { report.updated += 1 } else { report.created += 1 }
                report.titles.append(page.record.title)
                guard !options.dryRun else { continue }
                var r = page.record
                if let existing = try store.record(r.id) { r.createdAt = existing.createdAt }
                if r.kind == .manuscript, !Workflow.manual.contains(r.status) { r.status = Workflow.review }
                try store.save(r, reason: "import")
            }
            guard !options.dryRun else { return }
            for page in pages {
                if let parent = page.parentID, known.contains(parent),
                   try store.link(page.record.id, to: "notion:" + parent, as: .partOf) != nil { report.links += 1 }
                for target in page.linkedIDs where known.contains(target) && target != page.notionID {
                    if try store.link(page.record.id, to: "notion:" + target, as: .related) != nil { report.links += 1 }
                }
                if let anchor = options.linkTo, page.parentID.map({ !known.contains($0) }) ?? true,
                   try store.link(page.record.id, to: anchor, as: options.relation) != nil { report.links += 1 }
            }
        }
        store.onChange?()
        return report
    }

    func parse(_ text: String, url: URL, options: MarkdownBridge.ImportOptions) -> Page {
        let (title, notionID) = Self.splitName(url.deletingPathExtension().lastPathComponent)
        let parentFolder = url.deletingLastPathComponent().lastPathComponent
        let parentID = Self.splitName(parentFolder).1.isEmpty ? nil : Self.splitName(parentFolder).1
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]
        var pageTitle = title
        if let first = lines.first, first.hasPrefix("# ") { pageTitle = String(first.dropFirst(2)); lines = lines.dropFirst() }
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines = lines.dropFirst() }

        var properties: [(String, String)] = []
        while let line = lines.first, let colon = line.range(of: ": "),
              line.distance(from: line.startIndex, to: colon.lowerBound) <= 40,
              !line.hasPrefix("#"), !line.hasPrefix("-"), !line.hasPrefix(">"),
              line[..<colon.lowerBound].first?.isLetter == true {
            properties.append((String(line[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces),
                               String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)))
            lines = lines.dropFirst()
        }
        var body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        var linked: [String] = []
        func extractLinks(_ s: String) -> String {
            let ns = s as NSString
            var out = s
            for m in Self.mdLink.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let label = ns.substring(with: m.range(at: 1))
                let target = (ns.substring(with: m.range(at: 2)).removingPercentEncoding ?? "") as NSString
                let (_, id) = Self.splitName((target.lastPathComponent as NSString).deletingPathExtension)
                if !id.isEmpty { linked.append(id) }
                out = (out as NSString).replacingCharacters(in: m.range, with: "[[\(label)]]")
            }
            return out
        }
        body = extractLinks(body)

        var kind = options.defaultKind
        var fields: [String: String] = [:]
        var tags = options.tags
        var status: String?
        for (key, raw) in properties {
            let value = extractLinks(raw)
            switch key.lowercased() {
            case "type", "kind", "category", "soort":
                if let k = RecordKind(loose: value) { kind = k }
                else if let s = SourceType(loose: value) { kind = .source; fields["sourceType"] = s.rawValue }
                else { fields["type"] = value }
            case "tags", "labels", "multi-select", "topics", "thema", "themes":
                tags += value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            case "status": status = value
            case "author", "authors", "auteur", "auteurs": fields["authors"] = value
            case "created", "created time", "last edited time", "aangemaakt": continue
            default:
                let k = Self.fieldKey(key)
                if !k.isEmpty, !value.isEmpty { fields[k] = value }
            }
        }
        var record = Record(id: "notion:" + (notionID.isEmpty ? MarkdownBridge.sanitise(pageTitle).lowercased() : notionID),
                            kind: kind, title: pageTitle, body: body, fields: fields,
                            tags: tags + QuickCapture.inlineTags(in: body), origin: "import")
        if let status, let s = kind.statuses.first(where: { $0.lowercased() == status.lowercased() }) { record.status = s }
        return Page(record: record, notionID: notionID, parentID: parentID, linkedIDs: linked)
    }

    /// `Transaction costs 1a2b…` → ("Transaction costs", "1a2b…").
    static func splitName(_ name: String) -> (String, String) {
        let ns = name as NSString
        guard let m = hexSuffix.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) else { return (name, "") }
        return (ns.substring(to: m.range.location), ns.substring(with: m.range(at: 1)))
    }

    /// `Publication year` → `publicationYear`; common names map onto CORTEX fields.
    static func fieldKey(_ name: String) -> String {
        let map = ["url": "url", "link": "url", "website": "url", "doi": "doi", "isbn": "isbn", "year": "year", "jaar": "year",
                   "journal": "container", "publisher": "container", "uitgever": "container", "pages": "pages",
                   "course": "course", "chapter": "chapter", "hoofdstuk": "chapter", "source": "provenance"]
        if let m = map[name.lowercased()] { return m }
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard let first = words.first else { return "" }
        return first.lowercased() + words.dropFirst().map(\.capitalized).joined()
    }
}
