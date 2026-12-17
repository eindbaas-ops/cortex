import CortexDomain
import CortexStore
import Foundation

/// Reads BibTeX (as exported by Zotero, Mendeley, JabRef, Google Scholar) into library sources.
/// Only what the file states is stored; nothing is looked up or completed.
public enum BibTeX {
    public struct Entry: Hashable, Sendable {
        public var type: String
        public var key: String
        public var fields: [String: String]
    }

    public static func parse(_ text: String) -> [Entry] {
        var entries: [Entry] = []
        let chars = Array(text)
        var i = 0
        func skipSpace() { while i < chars.count, chars[i].isWhitespace { i += 1 } }
        while i < chars.count {
            guard chars[i] == "@" else { i += 1; continue }
            i += 1
            var type = ""
            while i < chars.count, chars[i].isLetter { type.append(chars[i]); i += 1 }
            skipSpace()
            guard i < chars.count, chars[i] == "{" || chars[i] == "(" else { continue }
            let close: Character = chars[i] == "{" ? "}" : ")"
            i += 1
            let lower = type.lowercased()
            if ["comment", "preamble", "string"].contains(lower) {
                var depth = 1
                while i < chars.count, depth > 0 {
                    if chars[i] == "{" || chars[i] == "(" { depth += 1 }
                    if chars[i] == "}" || chars[i] == ")" { depth -= 1 }
                    i += 1
                }
                continue
            }
            var key = ""
            while i < chars.count, chars[i] != ",", chars[i] != close { key.append(chars[i]); i += 1 }
            var fields: [String: String] = [:]
            while i < chars.count, chars[i] != close {
                if chars[i] == "," { i += 1 }
                skipSpace()
                var name = ""
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || "_-".contains(chars[i]) { name.append(chars[i]); i += 1 }
                skipSpace()
                guard i < chars.count, chars[i] == "=" else { if i < chars.count, chars[i] != close { i += 1 }; continue }
                i += 1
                var value = ""
                repeat {
                    skipSpace()
                    if i < chars.count, chars[i] == "#" { i += 1; skipSpace() }
                    guard i < chars.count else { break }
                    if chars[i] == "{" {
                        var depth = 0
                        repeat {
                            if chars[i] == "{" { depth += 1 } else if chars[i] == "}" { depth -= 1 }
                            value.append(chars[i]); i += 1
                        } while i < chars.count && depth > 0
                    } else if chars[i] == "\"" {
                        i += 1
                        var depth = 0
                        while i < chars.count, !(chars[i] == "\"" && depth == 0) {
                            if chars[i] == "{" { depth += 1 } else if chars[i] == "}" { depth -= 1 }
                            value.append(chars[i]); i += 1
                        }
                        i += 1
                    } else {
                        while i < chars.count, !",#".contains(chars[i]), chars[i] != close, !chars[i].isWhitespace {
                            value.append(chars[i]); i += 1
                        }
                    }
                    skipSpace()
                } while i < chars.count && chars[i] == "#"
                if !name.isEmpty { fields[name.lowercased()] = clean(value) }
            }
            i += 1
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty { entries.append(Entry(type: lower, key: k, fields: fields)) }
        }
        return entries
    }

    /// Removes braces and the most common LaTeX escapes.
    static func clean(_ raw: String) -> String {
        var s = raw
        let accents: [(String, String)] = [
            (#"\"a"#, "ä"), (#"\"o"#, "ö"), (#"\"u"#, "ü"), (#"\"e"#, "ë"), (#"\"i"#, "ï"), (#"\"A"#, "Ä"), (#"\"O"#, "Ö"), (#"\"U"#, "Ü"),
            (#"\'e"#, "é"), (#"\'a"#, "á"), (#"\'o"#, "ó"), (#"\'i"#, "í"), (#"\'u"#, "ú"), (#"\`e"#, "è"), (#"\`a"#, "à"),
            (#"\^e"#, "ê"), (#"\^o"#, "ô"), (#"\c{c}"#, "ç"), (#"\c c"#, "ç"), (#"\ss"#, "ß"), (#"\o"#, "ø"), (#"\aa"#, "å"),
            (#"\~n"#, "ñ"), (#"\&"#, "&"), (#"\%"#, "%"), (#"\_"#, "_"), (#"\$"#, "$"),
        ]
        for (tex, char) in accents {
            s = s.replacingOccurrences(of: "{" + tex + "}", with: char).replacingOccurrences(of: tex, with: char)
        }
        s = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
            .replacingOccurrences(of: "---", with: "—").replacingOccurrences(of: "--", with: "–")
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `Oliver E. Williamson and Coase, R. H.` → `Williamson, Oliver E.; Coase, R. H.`
    static func authors(_ s: String) -> String {
        s.components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { name in
            if name.contains(",") { return name }
            let parts = name.split(separator: " ")
            guard parts.count > 1 else { return name }
            return "\(parts.last!), \(parts.dropLast().joined(separator: " "))"
        }.joined(separator: "; ")
    }

    public static func record(_ e: Entry) -> Record {
        let f = e.fields
        let type: SourceType = switch e.type {
        case "article", "inproceedings", "conference": .paper
        case "book", "booklet": .book
        case "incollection", "inbook": .chapter
        case "techreport": f["institution"].map { _ in .government } ?? .other
        case "online", "electronic", "www": .website
        case "misc": f["url"] != nil ? .website : .other
        case "legislation", "law": .legislation
        case "jurisdiction": .caseLaw
        default: .other
        }
        var fields: [String: String] = ["sourceType": type.rawValue, "citekey": e.key]
        fields["authors"] = f["author"].map(authors) ?? f["editor"].map(authors)
        fields["year"] = f["year"] ?? f["date"].map { String($0.prefix(4)) }
        fields["container"] = f["journal"] ?? f["journaltitle"] ?? f["booktitle"] ?? f["publisher"] ?? f["institution"] ?? f["howpublished"]
        fields["volume"] = f["volume"]
        fields["issue"] = f["number"] ?? f["issue"]
        fields["pages"] = f["pages"]
        fields["doi"] = f["doi"]
        fields["isbn"] = f["isbn"]
        fields["url"] = f["url"]
        fields["accessed"] = f["urldate"]
        fields["provenance"] = "Imported from BibTeX entry @\(e.type){\(e.key)}"
        return Record(id: "bib:" + e.key.lowercased(), kind: .source, title: f["title"] ?? e.key,
                      body: f["abstract"] ?? "", status: "To read", fields: fields.compactMapValues { $0 },
                      tags: (f["keywords"] ?? "").split(separator: ",").map { String($0) }, origin: "import")
    }

    /// Adds or updates sources. A source that already has the citation key is updated in place.
    /// Imported metadata stays unverified unless `options.sourcesVerified` says the person checked it;
    /// a source already verified in CORTEX keeps that.
    @discardableResult
    public static func importFile(_ url: URL, into store: RecordStore, options: MarkdownBridge.ImportOptions = .init()) throws -> MarkdownBridge.ImportReport {
        let text = try String(contentsOf: url, encoding: .utf8)
        var report = MarkdownBridge.ImportReport()
        try store.db.transaction {
            for e in parse(text) {
                var r = record(e)
                r.verified = options.sourcesVerified
                r.tags = Record.normalise(tags: r.tags + options.tags)
                if let existing = try store.source(citekey: e.key) {
                    r.id = existing.id
                    r.createdAt = existing.createdAt
                    r.status = existing.status
                    r.verified = existing.verified || options.sourcesVerified
                    r.body = r.body.isEmpty ? existing.body : r.body
                    r.tags = Record.normalise(tags: existing.tags + r.tags)
                    report.updated += 1
                } else {
                    report.created += 1
                }
                report.titles.append(r.title)
                guard !options.dryRun else { continue }
                try store.save(r, reason: "import")
                if let target = options.linkTo, try store.link(r.id, to: target, as: options.relation) != nil { report.links += 1 }
            }
        }
        return report
    }
}
