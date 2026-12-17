import CortexDomain
import Foundation

/// One cited work inside a citation group, e.g. `@williamson1985, p. 32`.
public struct CitationRef: Hashable, Sendable {
    public var key: String
    public var locator: String
}

/// A bracketed citation in a manuscript: `[@coase1937]`, `[@grant1996, p. 112; @simon1947]`.
/// The syntax is Pandoc's, so manuscripts stay portable.
public struct CitationGroup: Hashable, Sendable {
    public var range: Range<String.Index>
    public var refs: [CitationRef]
}

public enum Citations {
    static let pattern = try! NSRegularExpression(pattern: #"\[\s*-?@[^\[\]\n]+\]"#)

    public static func parse(_ text: String) -> [CitationGroup] {
        let ns = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: ns).compactMap { m in
            guard let range = Range(m.range, in: text) else { return nil }
            let inner = text[range].dropFirst().dropLast()
            let refs: [CitationRef] = inner.split(separator: ";").compactMap { part in
                var p = part.trimmingCharacters(in: .whitespaces)
                if p.hasPrefix("-") { p.removeFirst() }
                guard p.hasPrefix("@") else { return nil }
                p.removeFirst()
                let key = String(p.prefix { $0.isLetter || $0.isNumber || "_:.-".contains($0) })
                guard !key.isEmpty else { return nil }
                let locator = p.dropFirst(key.count).trimmingCharacters(in: CharacterSet(charactersIn: ", ").union(.whitespaces))
                return CitationRef(key: key, locator: locator)
            }
            return refs.isEmpty ? nil : CitationGroup(range: range, refs: refs)
        }
    }

    /// Distinct keys in order of first use.
    public static func keys(in text: String) -> [String] {
        var seen = Set<String>()
        return parse(text).flatMap(\.refs).map(\.key).filter { seen.insert($0.lowercased()).inserted }
    }
}

/// A formatted bibliography entry built only from metadata stored on a source record.
/// CORTEX never fills in missing bibliographic details.
public struct BibEntry: Codable, Hashable, Sendable {
    public var citekey: String
    public var sourceID: RecordID
    public var sourceType: String
    public var authors: [String]
    public var year: String
    public var title: String
    public var container: String
    public var volume: String
    public var issue: String
    public var pages: String
    public var doi: String
    public var isbn: String
    public var url: String
    /// APA-style reference as plain text and as HTML (with italics).
    public var formatted: String
    public var formattedHTML: String
    public var verified: Bool
}

public enum Bibliography {
    /// `Coase, R. H.; Williamson, O. E.` (or "and"-separated, BibTeX-style) → individual names.
    public static func authorList(_ authors: String) -> [String] {
        let normalised = authors.replacingOccurrences(of: " and ", with: ";").replacingOccurrences(of: " & ", with: ";")
        return normalised.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public static func familyName(_ author: String) -> String {
        if let comma = author.firstIndex(of: ",") { return String(author[..<comma]).trimmingCharacters(in: .whitespaces) }
        return author.split(separator: " ").last.map(String.init) ?? author
    }

    /// Author-date citation text without parentheses: `Jensen & Meckling, 1976, p. 308`.
    public static func inline(_ source: Record, locator: String = "") -> String {
        let families = authorList(source.fields["authors"] ?? "").map(familyName)
        let who: String = switch families.count {
        case 0: source.fields["container"].flatMap { $0.isEmpty ? nil : $0 } ?? shortTitle(source.title)
        case 1: families[0]
        case 2: "\(families[0]) & \(families[1])"
        default: "\(families[0]) et al."
        }
        var text = "\(who), \(year(source))"
        if !locator.isEmpty { text += ", " + normaliseLocator(locator) }
        return text
    }

    static func normaliseLocator(_ l: String) -> String {
        let t = l.trimmingCharacters(in: .whitespaces)
        if t.first?.isNumber == true { return (t.contains("-") || t.contains("–") ? "pp. " : "p. ") + t }
        return t
    }

    static func year(_ r: Record) -> String {
        let y = r.fields["year"]?.trimmingCharacters(in: .whitespaces) ?? ""
        return y.isEmpty ? "n.d." : y
    }

    static func shortTitle(_ t: String) -> String {
        let words = t.split(separator: " ")
        return words.count > 4 ? words.prefix(4).joined(separator: " ") + "…" : t
    }

    public static func entry(for source: Record) -> BibEntry {
        let f = source.fields
        let authors = authorList(f["authors"] ?? "")
        let type = source.sourceType ?? .other
        let v = { (k: String) in f[k]?.trimmingCharacters(in: .whitespaces) ?? "" }
        let names: String = switch authors.count {
        case 0: ""
        case 1: authors[0]
        case 2: "\(authors[0]), & \(authors[1])"
        default: authors.dropLast().joined(separator: ", ") + ", & " + authors.last!
        }
        let titleIsWork = [.book, .government, .companyReport, .legislation, .caseLaw].contains(type)
        let title = source.title.trimmingCharacters(in: .whitespaces)
        var plain = "", html = ""
        func add(_ p: String, _ h: String? = nil) { plain += p; html += h ?? escape(p) }

        if !names.isEmpty { add(names + " ") }
        add("(\(year(source))). ")
        if titleIsWork { add(title + ". ", "<em>\(escape(title))</em>. ") } else { add(title + ". ") }
        let container = v("container")
        if !container.isEmpty {
            if type == .paper {
                add(container, "<em>\(escape(container))</em>")
                if !v("volume").isEmpty { add(", " + v("volume"), ", <em>\(escape(v("volume")))</em>") }
                if !v("issue").isEmpty { add("(\(v("issue")))") }
                if !v("pages").isEmpty { add(", " + v("pages")) }
                add(". ")
            } else if type == .chapter {
                add("In ")
                add(container, "<em>\(escape(container))</em>")
                if !v("pages").isEmpty { add(" (pp. \(v("pages")))") }
                add(". ")
            } else {
                add(container + ". ")
            }
        }
        if !v("doi").isEmpty {
            let doi = v("doi").replacingOccurrences(of: "https://doi.org/", with: "")
            add("https://doi.org/\(doi)", "<a href=\"https://doi.org/\(escape(doi))\">https://doi.org/\(escape(doi))</a>")
        } else if !v("url").isEmpty, v("url").hasPrefix("http") {
            add(v("url"), "<a href=\"\(escape(v("url")))\">\(escape(v("url")))</a>")
            if !v("accessed").isEmpty { add(" (accessed \(v("accessed")))") }
        }
        return BibEntry(citekey: v("citekey"), sourceID: source.id, sourceType: type.rawValue, authors: authors,
                        year: year(source), title: title, container: container, volume: v("volume"), issue: v("issue"),
                        pages: v("pages"), doi: v("doi"), isbn: v("isbn"), url: v("url"),
                        formatted: plain.trimmingCharacters(in: .whitespaces),
                        formattedHTML: html.trimmingCharacters(in: .whitespaces), verified: source.verified)
    }

    /// Sorted APA-style: by first author's family name, then year.
    public static func sorted(_ entries: [BibEntry]) -> [BibEntry] {
        entries.sorted { a, b in
            let fa = a.authors.first.map(familyName) ?? a.title, fb = b.authors.first.map(familyName) ?? b.title
            return fa.localizedCaseInsensitiveCompare(fb) == .orderedSame ? a.year < b.year
                : fa.localizedCaseInsensitiveCompare(fb) == .orderedAscending
        }
    }
}

public enum Citekey {
    /// `coase1937nature`: first author's family name, year and first significant title word.
    public static func suggest(authors: String, year: String, title: String, existing: Set<String> = []) -> String {
        func ascii(_ s: String) -> String {
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let family = Bibliography.authorList(authors).first.map(Bibliography.familyName).map(ascii) ?? ""
        let stop: Set<String> = ["the", "a", "an", "on", "of", "towards", "toward", "de", "het", "een"]
        let word = title.split(separator: " ").map { ascii(String($0)) }.first { !$0.isEmpty && !stop.contains($0) } ?? ""
        var base = (family.isEmpty ? word : family) + year.filter(\.isNumber) + (family.isEmpty ? "" : word)
        if base.isEmpty { base = "source" }
        var key = base
        var suffix = Character("a")
        while existing.contains(key) {
            key = base + String(suffix)
            suffix = Character(UnicodeScalar(suffix.unicodeScalars.first!.value + 1)!)
        }
        return key
    }
}

func escape(_ s: String) -> String {
    var out = ""
    out.reserveCapacity(s.count)
    for c in s {
        switch c {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        default: out.append(c)
        }
    }
    return out
}
