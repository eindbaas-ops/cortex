import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum FeedDate {
    /// RSS (RFC 822), Atom (RFC 3339) and the "Dec 21, 2026" style of web pages.
    public static func parse(_ text: String) -> Date? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= 8 else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        for p in ["EEE, d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm:ss Z",
                  "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "MMM d, yyyy", "MMMM d, yyyy", "d MMMM yyyy"] {
            f.dateFormat = p
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}

public struct ParsedItem: Equatable, Sendable {
    public var url = ""
    public var title = ""
    public var summary = ""
    public var author = ""
    public var image = ""
    public var published: Date?
    /// When it closes, for tenders.
    public var deadline: Date?
    /// The case a tender notice belongs to; a correction has the same one as the notice it corrects.
    public var reference = ""
    public init() {}
}

public struct ParsedFeed: Equatable, Sendable {
    public var title = ""
    public var items: [ParsedItem] = []
}

/// How a feed address is read.
public enum FeedKind: String, Sendable, CaseIterable {
    /// RSS or Atom.
    case feed
    /// A news page without a feed: its article cards (link, heading, date) are the items.
    case page
    /// OpenRouter's public model list: every model that appears in it is a release.
    case models
    /// TenderNed's public list of notices, with their closing dates.
    case tenders
    /// A company's public job board on Ashby.
    case jobs
}

public enum FeedReader {
    public enum Problem: Error, CustomStringConvertible {
        case unreadable
        public var description: String { "This address doesn't return a feed that can be read." }
    }

    public static func parse(_ data: Data, kind: FeedKind, url: URL, contentType: String = "") throws -> ParsedFeed {
        var feed: ParsedFeed
        switch kind {
        case .feed: feed = try XMLFeed.parse(data)
        case .page: feed = page(HTMLText.decode(data, contentType: contentType), url: url)
        case .models: feed = try models(data)
        case .tenders: feed = try tenders(data)
        case .jobs: feed = try jobs(data, url: url)
        }
        feed.items = feed.items.compactMap { i in
            var i = i
            tidy(&i)
            guard !i.url.isEmpty, let u = URL(string: i.url.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: url)?.absoluteURL,
                  ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
            i.url = u.absoluteString
            i.title = HTMLText.plain(i.title)
            i.author = String(HTMLText.plain(i.author).prefix(120))
            i.image = i.image.isEmpty ? "" : URL(string: i.image, relativeTo: url)?.absoluteURL.absoluteString ?? ""
            i.summary = String(HTMLText.plain(i.summary).prefix(700))
            if i.title.isEmpty { i.title = String(i.summary.prefix(120)) }
            return i.title.isEmpty ? nil : i
        }
        feed.title = HTMLText.plain(feed.title)
        if feed.items.isEmpty { throw Problem.unreadable }
        return feed
    }

    private static let img = HTMLText.regex(#"<img\b[^>]*>"#)
    /// Two aggregators that put their own page or bookkeeping where the article should be.
    private static func tidy(_ i: inout ParsedItem) {
        if URL(string: i.url)?.host?.hasSuffix("techmeme.com") == true,
           let article = HTMLText.matches(link, i.summary).compactMap({ HTMLText.attribute("href", in: $0[0]) })
               .first(where: { $0.hasPrefix("http") && !$0.contains("techmeme.com") }) {
            i.url = article
        }
        if HTMLText.plain(i.summary).hasPrefix("Article URL:") { i.summary = "" }
    }

    static func firstImage(_ html: String) -> String {
        HTMLText.matches(img, html).first.flatMap { HTMLText.attribute("src", in: $0[0]) } ?? ""
    }

    // MARK: Pages

    private static let card = HTMLText.regex(#"<article\b[^>]*>(.*?)</article\s*>"#)
    private static let link = HTMLText.regex(#"<a\b[^>]*>"#)
    private static let heading = HTMLText.regex(#"<h[1-6]\b[^>]*>(.*?)</h[1-6]\s*>"#)
    private static let para = HTMLText.regex(#"<p\b[^>]*>(.*?)</p\s*>"#)
    private static let time = HTMLText.regex(#"<time\b([^>]*)>(.*?)</time\s*>"#)
    private static let headed = HTMLText.regex(#"(<a\b[^>]*>)((?:(?!</a).)*<h[1-6]\b(?:(?!</a).)*)</a\s*>"#)

    static func page(_ html: String, url: URL) -> ParsedFeed {
        var items: [ParsedItem] = [], seen = Set<String>()
        for c in HTMLText.matches(card, html) {
            var i = ParsedItem()
            // The heading's own link when there is one; a card also links to its category.
            let own = HTMLText.matches(headed, c[1]).first
            // A card can carry a section label as its first heading; the longest one is the headline.
            // Without a heading, the link with the most words is the headline.
            let titles = HTMLText.matches(heading, own?[0] ?? c[1]).isEmpty ? HTMLText.matches(linked, c[1]) : HTMLText.matches(heading, own?[0] ?? c[1])
            guard let best = titles.max(by: { HTMLText.plain($0[1]).count < HTMLText.plain($1[1]).count }) else { continue }
            let h = HTMLText.plain(best[1])
            let hrefs = HTMLText.matches(link, c[1]).compactMap { HTMLText.attribute("href", in: $0[0]) }
            i.url = own.flatMap { HTMLText.attribute("href", in: $0[1]) } ?? (best[0].hasPrefix("<a") ? HTMLText.attribute("href", in: best[0]) : nil) ?? hrefs.last ?? ""
            i.title = h
            i.summary = HTMLText.matches(para, c[1]).map { HTMLText.plain($0[1]) }.max { $0.count < $1.count } ?? ""
            if let t = HTMLText.matches(time, c[1]).first {
                i.published = HTMLText.attribute("datetime", in: " " + t[1]).flatMap(FeedDate.parse) ?? FeedDate.parse(HTMLText.plain(t[2]))
            }
            i.image = firstImage(c[1])
            if !i.url.isEmpty, seen.insert(i.url).inserted { items.append(i) }
        }
        if items.isEmpty { items = listings(html) }
        return ParsedFeed(title: ReadableArticle(html: html, url: url).title, items: items)
    }

    private static let linked = HTMLText.regex(#"<a\b[^>]*>((?:(?!</a).)*)</a\s*>"#)
    private static let entry = HTMLText.regex(#"<h[2-6]\b[^>]*>((?:(?!</h[2-6]).)*?)(<a\b[^>]*>)((?:(?!</a).)*)</a\s*>(?:(?!</h[2-6]).)*</h[2-6]\s*>((?:(?!<h[1-6]\b).){0,2500})"#)
    private static let numbered = HTMLText.regex(#"/\d{3,}(/|$)"#)
    private static let dutchDate = HTMLText.regex(#"\b(\d{1,2}) (januari|februari|maart|april|mei|juni|juli|augustus|september|oktober|november|december) (\d{4})\b"#)

    /// Pages that list things for sale: headings that link to a numbered entry, each followed by its details.
    private static func listings(_ html: String) -> [ParsedItem] {
        var items: [ParsedItem] = [], seen = Set<String>()
        for m in HTMLText.matches(entry, html) {
            guard let href = HTMLText.attribute("href", in: m[2]), !HTMLText.matches(numbered, href).isEmpty, seen.insert(href).inserted else { continue }
            var i = ParsedItem()
            i.url = href
            i.title = HTMLText.plain(m[3])
            i.summary = HTMLText.plain(m[4].replacingOccurrences(of: "</li>", with: " · </li>").replacingOccurrences(of: "</span>", with: " </span>"))
            if let d = HTMLText.matches(dutchDate, i.summary).first {
                let months = ["januari", "februari", "maart", "april", "mei", "juni", "juli", "augustus", "september", "oktober", "november", "december"]
                let day = [(months.firstIndex(of: d[2].lowercased()) ?? 0) + 1, Int(d[1]) ?? 1].map { $0 < 10 ? "0\($0)" : "\($0)" }
                i.published = FeedDate.parse(([d[3]] + day).joined(separator: "-"))
            }
            items.append(i)
        }
        return items
    }

    // MARK: Tenders and jobs

    static func tenders(_ data: Data) throws -> ParsedFeed {
        struct List: Decodable { var content: [Notice] }
        struct Term: Decodable { var code: String?; var omschrijving: String? }
        struct Link: Decodable { var href: String }
        struct Notice: Decodable {
            var publicatieId: String, publicatieDatum: String, aanbestedingNaam: String
            var opdrachtgeverNaam: String?, sluitingsDatum: String?, opdrachtBeschrijving: String?, kenmerk: Int?
            var typePublicatie: Term?, procedure: Term?, typeOpdracht: Term?, link: Link?
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw Problem.unreadable }
        // Awards, changes to running contracts and early endings are not open to anyone.
        let open: Set<String> = ["AAO", "MAC", "VAK", "REC"]
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = TimeZone(identifier: "Europe/Amsterdam")
        local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        var seen = Set<Int>()
        return ParsedFeed(title: "TenderNed", items: list.content.compactMap { n in
            guard open.contains(n.typePublicatie?.code ?? ""), n.kenmerk.map({ seen.insert($0).inserted }) ?? true else { return nil }
            var i = ParsedItem()
            i.url = n.link?.href ?? "https://www.tenderned.nl/aankondigingen/overzicht/" + n.publicatieId
            i.title = n.aanbestedingNaam
            i.author = n.opdrachtgeverNaam ?? ""
            i.published = FeedDate.parse(n.publicatieDatum)
            i.reference = n.kenmerk.map { "tenderned:\($0)" } ?? ""
            i.deadline = n.sluitingsDatum.flatMap(local.date)
            i.summary = [n.opdrachtgeverNaam, n.typePublicatie?.omschrijving, n.typeOpdracht?.omschrijving].compactMap { $0 }.joined(separator: " · ")
                + ". " + (n.opdrachtBeschrijving ?? "")
            return i
        })
    }

    /// The board behind an address such as jobs.ashbyhq.com/n8n.
    static func jobBoard(_ url: URL) -> (url: URL, name: String)? {
        guard url.host?.lowercased() == "jobs.ashbyhq.com", let name = url.pathComponents.dropFirst().first,
              let api = URL(string: "https://api.ashbyhq.com/posting-api/job-board/\(name)?includeCompensation=true") else { return nil }
        return (api, name)
    }

    static func jobs(_ data: Data, url: URL) throws -> ParsedFeed {
        struct Board: Decodable { var jobs: [Job] }
        struct Place: Decodable { var location: String? }
        struct Pay: Decodable { var compensationTierSummary: String? }
        struct Job: Decodable {
            var title: String, jobUrl: String
            var location: String?, isRemote: Bool?, isListed: Bool?, publishedAt: String?, descriptionPlain: String?
            var secondaryLocations: [Place]?, compensation: Pay?
        }
        guard let board = try? JSONDecoder().decode(Board.self, from: data) else { throw Problem.unreadable }
        let name = url.lastPathComponent
        return ParsedFeed(title: name + " jobs", items: board.jobs.filter { $0.isListed != false }.map { j in
            var i = ParsedItem()
            i.url = j.jobUrl
            i.title = j.title
            i.author = name
            i.published = j.publishedAt.flatMap(FeedDate.parse)
            let places = ([j.location] + (j.secondaryLocations ?? []).map(\.location)).compactMap { $0 }
            // The Netherlands is named first when it is among many countries, so it survives the cut below.
            let sorted = places.filter { $0.contains("Netherlands") || $0.contains("Amsterdam") } + places.filter { !$0.contains("Netherlands") && !$0.contains("Amsterdam") }
            i.summary = [j.isRemote == true ? "Remote" : nil, sorted.prefix(5).joined(separator: ", ") + (sorted.count > 5 ? " and \(sorted.count - 5) more" : ""),
                         j.compensation?.compensationTierSummary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") + ". " + (j.descriptionPlain ?? "")
            return i
        })
    }

    /// Feeds a page announces in its head, for when someone adds a site's address instead of its feed.
    public static func discover(_ html: String, url: URL) -> [URL] {
        HTMLText.matches(HTMLText.regex(#"<link\b[^>]*>"#), html).compactMap { m in
            let type = HTMLText.attribute("type", in: m[0])?.lowercased() ?? ""
            guard type.contains("rss") || type.contains("atom"), let href = HTMLText.attribute("href", in: m[0]) else { return nil }
            return URL(string: href, relativeTo: url)?.absoluteURL
        }
    }

    // MARK: Model releases

    static func models(_ data: Data) throws -> ParsedFeed {
        struct List: Decodable { var data: [Model] }
        struct Model: Decodable {
            var id: String, name: String, created: Double
            var canonical_slug: String?, description: String?, context_length: Int?, is_open_weight: Bool?
            var pricing: [String: Price]?
        }
        // Prices are strings; other values in the same object are not and are skipped.
        struct Price: Decodable {
            var value: Double?
            init(from d: Decoder) throws { value = (try? d.singleValueContainer().decode(String.self)).flatMap(Double.init) }
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw Problem.unreadable }
        var seen = Set<String>(), items: [ParsedItem] = []
        // Variants (:free, :batch) share the slug of the plain model, whose id is shortest.
        // Ids starting with "~" only point to whatever is newest in a family; they are not releases.
        for m in list.data.sorted(by: { $0.id.count < $1.id.count }) where !m.id.hasPrefix("~") && seen.insert(m.canonical_slug ?? m.id).inserted {
            var i = ParsedItem()
            i.url = "https://openrouter.ai/" + m.id
            i.title = m.name
            i.published = Date(timeIntervalSince1970: m.created)
            var facts: [String] = []
            if let c = m.context_length, c > 0 { facts.append("\(c / 1000)k context") }
            if m.is_open_weight == true { facts.append("open weights") }
            if let a = m.pricing?["prompt"]?.value, let b = m.pricing?["completion"]?.value, a > 0 {
                facts.append(String(format: "$%.2f in, $%.2f out per million tokens", a * 1e6, b * 1e6))
            }
            i.summary = (facts.isEmpty ? "" : facts.joined(separator: " · ") + ". ") + (m.description ?? "")
            i.author = m.name.contains(":") ? String(m.name.prefix { $0 != ":" }) : ""
            items.append(i)
        }
        return ParsedFeed(title: "New AI models", items: items.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) })
    }
}

/// RSS 0.9x/1.0/2.0 and Atom.
private final class XMLFeed: NSObject, XMLParserDelegate {
    private var feed = ParsedFeed()
    private var item: ParsedItem?
    private var stack: [String] = []
    /// Depth at which the element being collected started; nested markup (Atom xhtml) adds to it.
    private var field: (name: String, depth: Int)?
    private var buffer = ""
    private var guid = ""
    private var content = ""

    static func parse(_ data: Data) throws -> ParsedFeed {
        let d = XMLFeed()
        // Some feeds start with blank lines, which XML does not allow before the declaration.
        let trimmed = data.drop { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
        let p = XMLParser(data: Data(trimmed))
        p.delegate = d
        // A feed that breaks off half-way still gives the items before the break.
        guard p.parse() || !d.feed.items.isEmpty else { throw FeedReader.Problem.unreadable }
        return d.feed
    }

    private static let fields: Set<String> = ["title", "link", "description", "summary", "content", "content:encoded", "pubDate", "published",
                                              "updated", "dc:date", "dc:creator", "author", "guid", "id"]

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        stack.append(name)
        if name == "item" || name == "entry" {
            item = ParsedItem(); guid = ""; content = ""; field = nil
            return
        }
        if item != nil {
            let type = a["type"] ?? ""
            switch name {
            case "media:content", "media:thumbnail":
                let isImage = name == "media:thumbnail" || a["medium"] == "image" || type.hasPrefix("image")
                    || (a["medium"] == nil && type.isEmpty)
                if isImage, item?.image.isEmpty == true { item?.image = a["url"] ?? "" }
            case "enclosure":
                if type.hasPrefix("image"), item?.image.isEmpty == true { item?.image = a["url"] ?? "" }
            case "link":
                if let href = a["href"], a["rel"] == nil || a["rel"] == "alternate" { if item?.url.isEmpty == true { item?.url = href } }
            default: break
            }
        }
        if name == "name", field?.name == "author" { buffer = "" }
        if field == nil, Self.fields.contains(name), item != nil || name == "title" { field = (name, stack.count); buffer = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters s: String) { if field != nil { buffer += s } }
    func parser(_ parser: XMLParser, foundCDATA d: Data) { if field != nil { buffer += String(decoding: d, as: UTF8.self) } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let depth = stack.count
        if !stack.isEmpty { stack.removeLast() }
        if name == "item" || name == "entry" {
            if var i = item {
                if i.url.isEmpty, guid.hasPrefix("http") { i.url = guid }
                if i.image.isEmpty { i.image = FeedReader.firstImage(i.summary) }
                if i.image.isEmpty { i.image = FeedReader.firstImage(content) }
                if i.summary.isEmpty { i.summary = content }
                feed.items.append(i)
            }
            item = nil; field = nil
            return
        }
        // Atom: <author><name>…</name><uri>…</uri></author>; only the name is wanted.
        if name == "name", field?.name == "author" {
            if item?.author.isEmpty == true { item?.author = buffer.trimmingCharacters(in: .whitespacesAndNewlines) }
            field = nil
            return
        }
        guard let f = field, f.name == name, f.depth == depth else { return }
        field = nil
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard item != nil else {
            if name == "title", feed.title.isEmpty { feed.title = text }
            return
        }
        switch name {
        case "title": if item?.title.isEmpty == true { item?.title = text }
        case "link": if item?.url.isEmpty == true, !text.isEmpty { item?.url = text }
        case "description", "summary": if item?.summary.isEmpty == true { item?.summary = text }
        case "content", "content:encoded": content = text
        case "pubDate", "published", "dc:date": item?.published = FeedDate.parse(text) ?? item?.published
        case "updated": if item?.published == nil { item?.published = FeedDate.parse(text) }
        case "author", "dc:creator": if item?.author.isEmpty == true { item?.author = text }
        case "guid", "id": guid = text
        default: break
        }
    }
}
