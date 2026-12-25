import CortexDomain
import CortexNews
import CortexPublish
import CortexStore
import Foundation

/// Outcomes of "add this site", which takes a few seconds online: started by one request, read by the next.
final class FeedJobs: @unchecked Sendable {
    struct Job: Encodable { var state: String; var feedID: String?; var error: String? }
    private var jobs: [String: Job] = [:]
    private let lock = NSLock()
    func start() -> String {
        let id = UUID().uuidString.lowercased()
        lock.withLock { jobs[id] = Job(state: "waiting") }
        return id
    }
    func finish(_ id: String, _ job: Job) { lock.withLock { jobs[id] = job } }
    subscript(id: String) -> Job? { lock.withLock { jobs[id] } }
}

/// The news hub: `/api/v1/news/…`. Reading and keeping only; nothing here publishes or posts anything.
extension ComposerAPI {
    struct NewsOut: Encodable {
        struct Watch: Encodable { var id: String; var name: String; var words: String }
        var items: [NewsItem]
        var watches: [Watch]
        var refreshing: Bool
        var refreshedAt: Date?
        var failing: Int
        /// Items connected to something else on the map: how many connections each has.
        var mapped: [String: Int]
    }
    struct LinksOut: Encodable {
        struct Node: Encodable { var link: String, id: RecordID, title: String, kindTitle: String, label: String, removable: Bool }
        var recordID: RecordID?
        var links: [Node]
    }
    struct ItemOut: Encodable { var item: NewsItem; var article: NewsText }
    struct SavedOut: Encodable {
        var id: RecordID, kind: String, kindTitle: String, title: String, excerpt: String
        var url: String, host: String, status: String, tags: [String], createdAt: Date, verified: Bool
        /// The news item with the same address, when there is one: it may have a picture.
        var itemID: String?
        /// Writing that uses this page.
        var usedIn: [Brief]
    }
    struct MapOut: Encodable {
        struct Node: Encodable { var id: String, title: String, kind: String, kindTitle: String, group: String, host: String, createdAt: Date }
        struct Edge: Encodable { var from: String, to: String, label: String }
        var nodes: [Node]
        var edges: [Edge]
        var total: Int
    }
    struct DraftOut: Encodable { var manuscript: RecordID; var source: RecordID; var existing: Bool }

    struct RadarsOut: Encodable { var radars: [Radar]; var signals: [Signal]; var feeds: [Feed]; var refreshing: Bool; var refreshedAt: Date? }

    private struct RadarIn: Decodable {
        var name: String, question: String?, strong: String?, words: String?, without: String?, places: [Radar.Place]?, feeds: [String]?
    }
    private struct AcceptIn: Decodable { var kind: Signal.State }
    private struct URLIn: Decodable { var url: String; var topic: String?; var radar: String? }
    private struct ItemIn: Decodable { var read: Bool?; var hidden: Bool? }
    private struct ReadIn: Decodable { var ids: [String] }
    private struct FeedIn: Decodable { var title: String?; var topic: String?; var enabled: Bool? }
    private struct WatchIn: Decodable { var name: String; var words: String }
    private struct MapIn: Decodable { var to: RecordID; var relation: String? }
    private struct UnlinkIn: Decodable { var link: String }
    private struct ChannelIn: Decodable { var text: String }
    private struct DraftIn: Decodable { var recordID: RecordID?; var new: Bool? }

    public func newsStore() throws -> NewsStore { try news.get() }

    func newsRoute(_ r: HTTPRequest, _ p: [String]) throws -> HTTPResponse {
        let news = try self.news.get()
        func item(_ id: String) throws -> NewsItem {
            guard let i = try news.item(id) else { throw Self.notFound("That item is no longer in the stream") }
            return i
        }
        func online() throws -> NewsRefresher {
            guard let refresher else { throw APIError(status: 503, message: "This CORTEX process does not go online") }
            return refresher
        }
        func webURL(_ s: String) throws -> URL {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let u = URL(string: t.contains("://") ? t : "https://" + t), NewsFetcher.isPublic(u) else { throw Self.bad("That is not a public web address") }
            return u
        }
        switch (r.method, p.count, p.first ?? "") {
        case ("GET", 0, _):
            let state = try news.refreshState(), items = try news.items()
            return .json(NewsOut(items: items, watches: try news.watches().map { .init(id: $0.id, name: $0.name, words: $0.words) },
                                 refreshing: state.running, refreshedAt: state.last,
                                 failing: try news.feeds().filter { $0.enabled && !$0.lastError.isEmpty }.count,
                                 mapped: try mapped(items)))
        case ("POST", 1, "refresh"):
            try online().refresh()
            return .json(["started": "true"], status: 202)
        case ("POST", 1, "read"):
            for id in try decode(ReadIn.self, r).ids.prefix(2000) { try news.set(id, read: true) }
            return .json(["ok": "true"])

        // Items
        case ("POST", 1, "items"):
            let i = try news.item(forURL: try webURL(try decode(URLIn.self, r).url).absoluteString)
            try fetchText(i, news, try online())
            return .json(ItemOut(item: i, article: try news.text(i.id)), status: 201)
        case ("GET", 2, "items"):
            let i = try item(p[1])
            return .json(ItemOut(item: i, article: try news.text(i.id)))
        case ("PUT", 2, "items"):
            let i = try item(p[1]), body = try decode(ItemIn.self, r)
            try news.set(i.id, read: body.read, hidden: body.hidden)
            return .json(try item(i.id))
        case ("POST", 3, "items") where p[2] == "fetch":
            let i = try item(p[1])
            try fetchText(i, news, try online())
            return .json(ItemOut(item: i, article: try news.text(i.id)), status: 202)
        case ("GET", 3, "items") where p[2] == "image":
            guard let refresher, let data = refresher.image(for: try item(p[1])) else { return HTTPResponse(status: 202) }
            guard let type = NewsRefresher.imageType(data) else { return .error(404, "No picture") }
            return HTTPResponse(status: 200, headers: ["Content-Type": type, "Cache-Control": "private, max-age=86400"], body: data)
        case ("POST", 3, "items") where p[2] == "keep":
            let i = try item(p[1])
            let rec = try keep(i, news)
            return .json(["recordID": rec.id], status: 201)
        case ("POST", 3, "items") where p[2] == "unkeep":
            let i = try item(p[1])
            if let rec = try page(at: i.url, linked: i.recordID) {
                guard rec.kind == .weblink else { throw APIError(status: 422, message: "This page is a source in your library, so it stays.") }
                try checkUnmapped(rec)
                try archive(rec)
            }
            try news.set(i.id, recordID: nil)
            return .json(["ok": "true"])
        // Connecting an article to something already on the map. The article is kept first, so it has a place there.
        case ("GET", 3, "items") where p[2] == "links":
            let i = try item(p[1])
            return .json(try links(of: try page(at: i.url, linked: i.recordID)))
        case ("POST", 3, "items") where p[2] == "links":
            let i = try item(p[1]), body = try decode(MapIn.self, r)
            guard let relation = Relation(rawValue: body.relation ?? Relation.related.rawValue) else { throw Self.bad("Unknown relation") }
            guard let node = try store.record(body.to), node.status != "Archived" else { throw Self.notFound("That is no longer on the map") }
            guard try page(at: i.url, linked: i.recordID)?.id != node.id else { throw Self.bad("That is this article itself") }
            let rec = try keep(i, news)
            _ = try store.link(rec.id, to: node.id, as: relation, origin: "composer")
            return .json(try links(of: rec), status: 201)
        case ("POST", 4, "items") where p[2] == "links" && p[3] == "remove":
            let i = try item(p[1]), id = try decode(UnlinkIn.self, r).link
            // Only connections made from the article: one that comes from a piece of writing is its citation.
            guard let rec = try page(at: i.url, linked: i.recordID), let l = try store.link(id: id), l.fromID == rec.id else { throw Self.notFound("That connection is not there") }
            try store.unlink(id)
            return .json(try links(of: rec))
        case ("POST", 3, "items") where p[2] == "draft":
            let i = try item(p[1])
            let source = try source(from: i, news)
            return .json(try draft(on: source, new: try decode(DraftIn.self, r).new == true), status: 201)

        // Saved pages, the map, writing on something already saved
        case ("GET", 1, "saved"): return .json(try saved(news))
        case ("POST", 3, "saved") where p[2] == "archive":
            guard let rec = try store.record(p[1]), rec.kind == .weblink else { throw Self.bad("Only bookmarks can be put away here") }
            try checkUnmapped(rec)
            try archive(rec)
            let i = NewsStore.id(for: rec.fields["url"] ?? "")
            if try news.item(i)?.recordID == rec.id { try news.set(i, recordID: nil) }
            return .json(["ok": "true"])
        case ("POST", 1, "draft"):
            let i = try decode(DraftIn.self, r)
            guard let id = i.recordID, var rec = try store.record(id) else { throw Self.notFound() }
            guard [.source, .weblink].contains(rec.kind) else { throw Self.bad("Writing starts from a saved page or a source") }
            if rec.kind == .weblink { rec = try makeSource(rec, article: nil) }
            return .json(try draft(on: rec, new: i.new == true), status: 201)
        case ("GET", 1, "map"): return .json(try map())

        // Feeds and watches
        case ("GET", 1, "feeds"): return .json(try news.feeds())
        case ("POST", 1, "feeds"):
            let i = try decode(URLIn.self, r), url = try webURL(i.url), net = try online(), jobs = feedJobs
            let radar = try i.radar.map { try self.radar($0, news) }
            let job = jobs.start()
            net.add(url, topic: radar?.name ?? String((i.topic ?? "").prefix(40)), radarOnly: radar != nil) { result in
                switch result {
                case .success(let id):
                    if let radar { try? news.attach(feed: id, to: radar.id) }
                    jobs.finish(job, .init(state: "ok", feedID: id))
                case .failure(let e): jobs.finish(job, .init(state: "failed", error: e.description))
                }
            }
            return .json(["job": job], status: 202)
        case ("GET", 3, "feeds") where p[1] == "jobs":
            guard let j = feedJobs[p[2]] else { throw Self.notFound() }
            return .json(j)
        case ("PUT", 2, "feeds"):
            guard try news.feeds().contains(where: { $0.id == p[1] }) else { throw Self.notFound() }
            let i = try decode(FeedIn.self, r)
            try news.update(feed: p[1], title: i.title, topic: i.topic, enabled: i.enabled)
            if i.enabled == true { refresher?.check(feedID: p[1]) }
            return .json(try news.feeds())
        case ("POST", 1, "watches"):
            let i = try decode(WatchIn.self, r)
            let words = i.words.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !words.isEmpty else { throw Self.bad("Give at least one word to watch for") }
            try news.addWatch(name: i.name.isEmpty ? words[0] : i.name, words: words.joined(separator: ", "))
            return .json(try news.watches(), status: 201)
        case ("POST", 3, "watches") where p[2] == "remove":
            try news.removeWatch(p[1])
            return .json(try news.watches())

        // Radars: standing questions, and what you decide about each finding
        case ("GET", 1, "radars"):
            let state = try news.refreshState()
            return .json(RadarsOut(radars: try news.radars(), signals: try news.signals(), feeds: try news.feeds(), refreshing: state.running, refreshedAt: state.last))
        case ("POST", 1, "radars"):
            let new = try radar(from: try decode(RadarIn.self, r), id: UUID().uuidString.lowercased().filter { $0 != "-" })
            try news.save(new)
            return .json(try radar(new.id, news), status: 201)
        case ("PUT", 2, "radars"):
            let old = try radar(p[1], news)
            try news.save(try radar(from: try decode(RadarIn.self, r), id: old.id, feeds: old.feeds))
            return .json(try radar(old.id, news))
        case ("POST", 3, "radars") where p[2] == "remove":
            try news.removeRadar(try radar(p[1], news).id)
            return .json(["ok": "true"])
        case ("POST", 3, "signals") where p[2] == "accept":
            guard let s = try news.signal(p[1]) else { throw Self.notFound("That finding is gone") }
            let kind = try decode(AcceptIn.self, r).kind
            guard kind == .research || kind == .opportunity else { throw Self.bad("Accept a finding as research or as an opportunity") }
            let rec = try accept(s, as: kind, radar: try radar(s.radar, news))
            try news.decide(s.id, kind, recordID: rec.id)
            return .json(try news.signal(s.id), status: 201)
        case ("POST", 3, "signals") where p[2] == "dismiss" || p[2] == "restore":
            guard let s = try news.signal(p[1]) else { throw Self.notFound("That finding is gone") }
            guard s.recordID == nil else { throw APIError(status: 422, message: "This finding is already a record in CORTEX. Change it there.") }
            try news.decide(s.id, p[2] == "dismiss" ? .dismissed : .new)
            return .json(try news.signal(s.id))

        // Channel texts: written here, sent from the app's Publications screen once the piece is approved.
        case ("GET", 2, "channels"):
            guard let m = try store.record(p[1]), m.kind == .manuscript else { throw Self.notFound("Not a manuscript") }
            return .json(try channels(m, news))
        case ("PUT", 3, "channels"):
            guard let m = try store.record(p[1]), m.kind == .manuscript else { throw Self.notFound("Not a manuscript") }
            guard let c = Channel(rawValue: p[2]) else { throw Self.bad("Unknown channel \(p[2])") }
            try news.setChannelText(m.id, channel: c.rawValue, text: String(try decode(ChannelIn.self, r).text.prefix(100_000)))
            return .json(try channels(m, news))
        default:
            throw Self.notFound("No such route")
        }
    }

    private func radar(_ id: String, _ news: NewsStore) throws -> Radar {
        guard let r = try news.radars().first(where: { $0.id == id }) else { throw Self.notFound("That radar is gone") }
        return r
    }

    private func radar(from i: RadarIn, id: String, feeds: [String] = []) throws -> Radar {
        func list(_ s: String?) -> String {
            (s ?? "").split(whereSeparator: { ",\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        let name = i.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Self.bad("Give the radar a name") }
        return Radar(id: id, name: String(name.prefix(60)), question: i.question ?? "", strong: list(i.strong), words: list(i.words), without: list(i.without),
                     places: (i.places ?? []).filter { URL(string: $0.url).map(NewsFetcher.isPublic) ?? false }, feeds: i.feeds ?? feeds)
    }

    /// Makes the record a finding becomes. A tender becomes a Tender; the same page is never recorded twice.
    private func accept(_ s: Signal, as kind: Signal.State, radar: Radar) throws -> Record {
        if let id = s.recordID, let r = try store.record(id), r.status != "Archived" { return r }
        let tender = kind == .opportunity && Self.host(s.url) == "tenderned.nl"
        let wanted: RecordKind = kind == .research ? .research : tender ? .tender : .opportunity
        if let r = try store.records(.init(kinds: [wanted])).first(where: {
            $0.status != "Archived" && NewsStore.canonical($0.fields["url"] ?? "") == NewsStore.canonical(s.url)
        }) { return r }
        var parts = [s.why.isEmpty ? s.summary : s.why]
        if !s.next.isEmpty { parts.append("**Next step:** " + s.next) }
        if !s.uncertain.isEmpty { parts.append("**Not certain:** " + s.uncertain) }
        var r = Record(kind: wanted, title: s.title, body: parts.filter { !$0.isEmpty }.joined(separator: "\n\n"), fields: ["url": s.url], tags: [radar.name])
        if !tender { r.fields["source"] = s.source }
        r.dueDate = s.deadline
        r.origin = "composer"
        return try store.save(r)
    }

    struct ChannelOut: Encodable { var id: String, title: String, limit: Int?, text: String, edited: Bool }

    private func channels(_ m: Record, _ news: NewsStore) throws -> [ChannelOut] {
        let kept = try news.channelTexts(m.id), url = try store.publicationState(m.id).publicURL
        return Channel.allCases.map { c in
            ChannelOut(id: c.rawValue, title: c.title, limit: c.limit,
                       text: kept[c.rawValue] ?? c.prepare(title: m.title, abstract: m.fields["abstract"] ?? "", body: m.body, publicURL: url),
                       edited: kept[c.rawValue] != nil)
        }
    }

    private func fetchText(_ i: NewsItem, _ news: NewsStore, _ net: NewsRefresher) throws {
        guard try news.text(i.id).state != "ok" else { return }
        try news.markWaiting(i.id)
        net.read(i)
    }

    // MARK: Records

    private static let pageKinds: [RecordKind] = [.source, .weblink]

    /// The record already kept for an address, whoever saved it (the clipper, Composer, the hub). A source wins over a bookmark.
    private func page(at url: String, linked: RecordID? = nil) throws -> Record? {
        let known = try linked.flatMap { try store.record($0) }.flatMap { $0.status == "Archived" ? nil : $0 }
        if let known, known.kind == .source { return known }
        let wanted = NewsStore.canonical(url)
        return try store.records(.init(kinds: Self.pageKinds))
            .filter { !($0.fields["url"] ?? "").isEmpty && $0.status != "Archived" && NewsStore.canonical($0.fields["url"]!) == wanted }
            .min { ($0.kind == .source ? 0 : 1) < ($1.kind == .source ? 0 : 1) } ?? known
    }

    /// Keeps an item as a bookmark (a Link in CORTEX), or finds what was already kept.
    private func keep(_ i: NewsItem, _ news: NewsStore) throws -> Record {
        var rec = try page(at: i.url, linked: i.recordID)
        if rec == nil {
            var new = Record(kind: .weblink, title: i.title, body: i.summary, fields: ["url": i.url], tags: i.topic.isEmpty ? [] : [i.topic])
            new.origin = "composer"
            rec = try store.save(new)
        }
        try news.set(i.id, recordID: rec!.id)
        return rec!
    }

    private func links(of rec: Record?) throws -> LinksOut {
        guard let rec else { return LinksOut(recordID: nil, links: []) }
        return LinksOut(recordID: rec.id, links: try store.connections(of: rec.id).filter { $0.other.status != "Archived" }.map { c in
            .init(link: c.link.id, id: c.other.id, title: c.other.displayTitle, kindTitle: c.other.kind.title,
                  label: c.outgoing ? c.link.relation.forward : c.link.relation.inverse, removable: c.outgoing)
        })
    }

    private func mapped(_ items: [NewsItem]) throws -> [String: Int] {
        guard items.contains(where: { $0.recordID != nil }) else { return [:] }
        var degree: [RecordID: Int] = [:]
        for l in try store.links() { degree[l.fromID, default: 0] += 1; degree[l.toID, default: 0] += 1 }
        var out: [String: Int] = [:]
        for i in items { if let r = i.recordID, let n = degree[r] { out[i.id] = n } }
        return out
    }

    /// Putting a bookmark away would take its connections off the map with it, so those are removed knowingly first.
    private func checkUnmapped(_ rec: Record) throws {
        guard let c = try store.connections(of: rec.id).first(where: { $0.outgoing && $0.other.status != "Archived" }) else { return }
        throw APIError(status: 422, message: "This page is mapped to “\(c.other.displayTitle)”. Remove that connection first.")
    }

    private func archive(_ rec: Record) throws {
        var r = rec
        r.status = "Archived"
        _ = try store.save(r)
    }

    private func source(from i: NewsItem, _ news: NewsStore) throws -> Record {
        let t = try news.text(i.id)
        let kept = try page(at: i.url, linked: i.recordID) ?? Record(kind: .weblink, title: i.title, fields: ["url": i.url])
        let rec = try makeSource(kept, article: (i, t))
        try news.set(i.id, recordID: rec.id)
        return rec
    }

    /// Turns a kept page into a citable source. Only fills in what the page itself says; existing details are never replaced.
    private func makeSource(_ record: Record, article: (item: NewsItem, text: NewsText)?) throws -> Record {
        var r = record
        let wasSource = r.kind == .source
        r.change(kind: .source)
        let url = r.fields["url"] ?? ""
        let host = Self.host(url)
        func fill(_ k: String, _ v: String) { if (r.fields[k] ?? "").isEmpty, !v.isEmpty { r.fields[k] = v } }
        fill("sourceType", SourceType.website.rawValue)
        let today = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        if !wasSource {
            fill("accessed", today)
            fill("provenance", "Read from the web page at this address on \(today); details not yet checked against the original. The citation key was made by CORTEX.")
        }
        if let a = article {
            // A feed often names itself as the author; that is the publisher, not a person.
            if a.item.author.caseInsensitiveCompare(a.item.feedTitle) != .orderedSame { fill("authors", a.item.author) }
            fill("container", a.text.site.isEmpty ? host : a.text.site)
            fill("year", String(ISO8601DateFormatter().string(from: a.item.published).prefix(4)))
            if !a.text.text.isEmpty, r.body.isEmpty || r.body == a.item.summary { r.body = a.text.text }
            else if r.body.isEmpty { r.body = a.item.summary }
        }
        if (r.fields["citekey"] ?? "").isEmpty { r.fields["citekey"] = try freeCiteKey(host: host, title: r.title, year: r.fields["year"] ?? "") }
        if !wasSource { r.origin = "composer"; r.verified = false }
        return r == record ? r : try store.save(r)
    }

    private func freeCiteKey(host: String, title: String, year: String) throws -> String {
        func ascii(_ s: some StringProtocol) -> String {
            String(s).folding(options: .diacriticInsensitive, locale: nil).lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        let site = ascii(host.split(separator: ".").dropLast().last ?? "web")
        let word = title.split { !$0.isLetter && !$0.isNumber }.map(ascii).first { $0.count > 4 } ?? "page"
        let base = site + year + word
        var key = base, n = 2
        while try store.source(citekey: key) != nil { key = "\(base)-\(n)"; n += 1 }
        return key
    }

    /// A draft that cites the source. Asking again reopens the draft already begun, unless a new one is wanted.
    private func draft(on source: Record, new: Bool) throws -> DraftOut {
        var source = source
        if (source.fields["citekey"] ?? "").isEmpty { source = try makeSource(source, article: nil) }
        if !new, let begun = try store.connections(of: source.id)
            .first(where: { !$0.outgoing && $0.link.relation == .cites && $0.other.kind == .manuscript && $0.other.status == Workflow.draft })?.other {
            return DraftOut(manuscript: begun.id, source: source.id, existing: true)
        }
        var m = Record(kind: .manuscript, title: "On “\(Self.shortened(source.title, 90))”", body: "")
        // The opening paragraph, quoted and cited, so the page is there to push against.
        if let first = source.body.components(separatedBy: "\n\n").first(where: { $0.count > 60 && !$0.hasPrefix("#") }) {
            let quote = String(first.drop { "> -".contains($0) })
            m.body = "> \(Self.shortened(quote, 420)) [@\(source.fields["citekey"]!)]\n\n"
        }
        m.origin = "composer"
        m = try store.save(m)
        _ = try store.link(m.id, to: source.id, as: .cites, origin: "composer")
        return DraftOut(manuscript: m.id, source: source.id, existing: false)
    }

    private static func shortened(_ s: String, _ max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max)).split(separator: " ").dropLast().joined(separator: " ") + "…"
    }

    private static func host(_ url: String) -> String {
        let h = URL(string: url)?.host?.lowercased() ?? ""
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    private func saved(_ news: NewsStore) throws -> [SavedOut] {
        try store.records(.init(kinds: Self.pageKinds + [.quotation])).filter { $0.status != "Archived" }
            .sorted { $0.createdAt > $1.createdAt }.map { r in
                let url = r.fields["url"] ?? ""
                let item = url.isEmpty ? nil : try news.item(NewsStore.id(for: url))
                return SavedOut(id: r.id, kind: r.kind.rawValue, kindTitle: r.kind.title, title: r.displayTitle, excerpt: String(r.body.prefix(260)), url: url,
                                host: Self.host(url), status: r.status, tags: r.tags, createdAt: r.createdAt, verified: r.verified,
                                itemID: item?.image.isEmpty == false ? item?.id : nil,
                                usedIn: try store.connections(of: r.id).map(\.other).filter { $0.kind.area == .writing }.map(Brief.init))
            }
    }

    /// Everything in CORTEX and how it hangs together, newest first when there is too much to draw.
    private func map(limit: Int = 700) throws -> MapOut {
        let all = try store.records().filter { $0.status != "Archived" }.sorted { $0.updatedAt > $1.updatedAt }
        let shown = all.prefix(limit)
        let ids = Set(shown.map(\.id))
        return MapOut(
            nodes: shown.map { r in
                let group = switch r.kind {
                case .source, .weblink, .quotation, .annotation: "pages"
                default:
                    switch r.kind.area {
                    case .writing: "writing"
                    case .inbox: "notes"
                    case .strategy, .opportunities, .ventures: "strategy"
                    default: "ideas"
                    }
                }
                return .init(id: r.id, title: r.displayTitle, kind: r.kind.rawValue, kindTitle: r.kind.title, group: group,
                             host: Self.host(r.fields["url"] ?? ""), createdAt: r.createdAt)
            },
            edges: try store.links().filter { ids.contains($0.fromID) && ids.contains($0.toID) }
                .map { .init(from: $0.fromID, to: $0.toID, label: $0.relation.forward) },
            total: all.count)
    }
}
