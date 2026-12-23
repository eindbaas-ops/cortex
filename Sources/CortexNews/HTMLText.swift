import Foundation

/// Turning web pages and feed snippets into plain text. Nothing from a page is ever kept as HTML.
public enum HTMLText {
    static func regex(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    static func matches(_ re: NSRegularExpression, _ s: String) -> [[String]] {
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    static func replace(_ re: NSRegularExpression, _ s: String, with t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }

    private static let active = regex(#"<(script|style|noscript|svg|template|iframe)\b.*?</\1\s*>"#)
    private static let comments = regex("<!--.*?-->")
    private static let blockEnds = regex(#"</?(p|div|li|ul|ol|br|h[1-6]|blockquote|tr|td|section|article|figure)\b[^>]*>"#)
    private static let tags = regex("<[a-z/!?][^>]*>")
    private static let spaces = regex(#"\s+"#)
    private static let entity = regex(#"&(#x[0-9a-f]{1,6}|#[0-9]{1,7}|[a-z][a-z0-9]{1,30});"#)

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "hellip": "…", "bull": "•", "middot": "·",
        "euro": "€", "pound": "£", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "times": "×", "laquo": "«", "raquo": "»",
        "eacute": "é", "egrave": "è", "ecirc": "ê", "euml": "ë", "agrave": "à", "aacute": "á", "acirc": "â", "auml": "ä",
        "iuml": "ï", "iacute": "í", "icirc": "î", "oacute": "ó", "ocirc": "ô", "ouml": "ö", "uacute": "ú", "uuml": "ü",
        "ccedil": "ç", "ntilde": "ñ", "szlig": "ß", "oslash": "ø", "aring": "å", "aelig": "æ",
        "Eacute": "É", "Ouml": "Ö", "Uuml": "Ü", "Auml": "Ä",
    ]

    /// Decodes character references once (so `&amp;lt;` becomes `&lt;`, not `<`).
    public static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in entity.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let name = ns.substring(with: m.range(at: 1))
            var decoded: String?
            if name.hasPrefix("#") {
                let hex = name.lowercased().hasPrefix("#x")
                if let v = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), let u = Unicode.Scalar(v), v >= 32 || v == 10 {
                    decoded = String(Character(u))
                }
            } else {
                decoded = named[name] ?? named[name.lowercased()]
            }
            out += decoded ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// One line of plain text from an HTML fragment.
    public static func plain(_ html: String) -> String {
        var s = replace(active, html, with: " ")
        s = replace(comments, s, with: " ")
        s = replace(blockEnds, s, with: " ")
        s = replace(tags, s, with: "")
        return replace(spaces, unescape(s), with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Text of a downloaded page, using the declared character set.
    public static func decode(_ data: Data, contentType: String) -> String {
        let head = String(decoding: data.prefix(2048), as: UTF8.self)
        let declared = (matches(regex(#"charset\s*=\s*["']?([a-z0-9_-]+)"#), contentType + " " + head).first?[1] ?? "").lowercased()
        if ["iso-8859-1", "latin1", "windows-1252", "iso-8859-15"].contains(declared) {
            return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func attribute(_ name: String, in tag: String) -> String? {
        let m = matches(regex(#"[\s"']\#(name)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#), tag).first
        return m.map { unescape([$0[1], $0[2], $0[3]].first { !$0.isEmpty } ?? "") }
    }
}

/// The readable part of a web article.
public struct ReadableArticle: Equatable, Sendable {
    public var title = ""
    public var site = ""
    public var author = ""
    public var published: Date?
    public var image = ""
    public var summary = ""
    /// Paragraphs as Markdown, separated by blank lines. Empty when the page has no readable text.
    public var text = ""

    private static let junk = HTMLText.regex(#"<(script|style|noscript|svg|template|iframe|nav|footer|aside|form|button|figure)\b.*?</\1\s*>"#)
    private static let comment = HTMLText.regex("<!--.*?-->")
    private static let article = HTMLText.regex(#"<article\b[^>]*>(.*?)</article\s*>"#)
    private static let main = HTMLText.regex(#"<main\b[^>]*>(.*)</main\s*>"#)
    private static let blocks = HTMLText.regex(#"<(p|h2|h3|h4|li|blockquote|pre)\b[^>]*>(.*?)</\1\s*>"#)
    private static let anchors = HTMLText.regex(#"<a\b[^>]*>(.*?)</a\s*>"#)
    private static let metas = HTMLText.regex(#"<meta\b[^>]*>"#)
    private static let titleTag = HTMLText.regex(#"<title\b[^>]*>(.*?)</title\s*>"#)

    public init() {}

    public init(html: String, url: URL) {
        var meta: [String: String] = [:]
        for m in HTMLText.matches(Self.metas, html) {
            guard let key = HTMLText.attribute("property", in: m[0]) ?? HTMLText.attribute("name", in: m[0]),
                  let value = HTMLText.attribute("content", in: m[0]), !value.isEmpty, meta[key.lowercased()] == nil else { continue }
            meta[key.lowercased()] = value
        }
        title = HTMLText.plain(meta["og:title"] ?? HTMLText.matches(Self.titleTag, html).first?[1] ?? "")
        site = HTMLText.plain(meta["og:site_name"] ?? "")
        let by = meta["author"] ?? meta["article:author"] ?? ""
        author = by.contains("://") ? "" : HTMLText.plain(by)
        published = (meta["article:published_time"] ?? meta["date"]).flatMap(FeedDate.parse)
        image = meta["og:image"].flatMap { URL(string: $0, relativeTo: url)?.absoluteString } ?? ""
        summary = HTMLText.plain(meta["og:description"] ?? meta["description"] ?? "")

        var body = HTMLText.replace(Self.comment, html, with: "")
        body = HTMLText.replace(Self.junk, body, with: " ")
        let candidates = HTMLText.matches(Self.article, body).map { Self.paragraphs($0[1]) }
            + HTMLText.matches(Self.main, body).map { Self.paragraphs($0[1]) }
        // An <article> can also be a teaser card, so it has to hold a real amount of text.
        let best = candidates.first { $0.joined().count > 600 } ?? Self.paragraphs(body)
        text = best.joined().count > 200 ? best.joined(separator: "\n\n") : ""
    }

    static func paragraphs(_ html: String) -> [String] {
        var seen = Set<String>()
        return HTMLText.matches(blocks, html).compactMap { m in
            let t = HTMLText.plain(m[2])
            let tag = m[1].lowercased()
            guard t.count > 2, seen.insert(t).inserted else { return nil }
            let linked = HTMLText.matches(anchors, m[2]).map { HTMLText.plain($0[1]).count }.reduce(0, +)
            // Menus and "read more" lists are nearly all link.
            if linked * 10 > t.count * 7, tag != "h2", tag != "h3" { return nil }
            switch tag {
            case "h2": return "## " + t
            case "h3", "h4": return "### " + t
            case "li": return t.count > 25 ? "- " + t : nil
            case "blockquote": return "> " + t
            default: return t
            }
        }
    }
}
