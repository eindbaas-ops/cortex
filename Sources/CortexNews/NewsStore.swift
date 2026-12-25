import CortexStore
import Foundation

public struct Feed: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var url: String
    public var title: String
    public var topic: String
    public var kind: String
    public var enabled: Bool
    public var lastChecked: Date?
    public var lastOK: Date?
    /// Why the last check failed; empty when it worked.
    public var lastError: String
    /// Items this feed brought in during the last seven days.
    public var recent: Int
    /// Read for a radar only; its items stay out of the News stream.
    public var radarOnly: Bool
}

public struct NewsItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var url: String
    public var title: String
    public var summary: String
    public var author: String
    public var image: String
    public var published: Date
    public var feedID: String
    public var feedTitle: String
    public var topic: String
    public var read: Bool
    public var hidden: Bool
    /// The CORTEX record this item was kept as.
    public var recordID: String?
    /// Items about the same event share a story.
    public var story: String
}

/// The article behind an item, once it has been fetched.
public struct NewsText: Codable, Hashable, Sendable {
    /// "" (never asked for), "waiting", "ok" or "failed".
    public var state: String
    public var text: String
    public var site: String
    public var error: String
}

/// News lives in its own file (`news.sqlite` beside the CORTEX database): it is a stream that comes and
/// goes, so it never fills up search, the inbox or backups. Keeping an item makes it a CORTEX record.
public final class NewsStore {
    public let db: SQLiteDatabase
    /// Items older than this leave the stream, unless they were kept.
    public static let keepDays = 45.0

    public init(path: String) throws {
        db = try SQLiteDatabase(path: path)
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS feeds (
            id TEXT PRIMARY KEY, url TEXT NOT NULL UNIQUE, title TEXT NOT NULL DEFAULT '', topic TEXT NOT NULL DEFAULT '',
            kind TEXT NOT NULL DEFAULT 'feed', enabled INTEGER NOT NULL DEFAULT 1, etag TEXT NOT NULL DEFAULT '',
            modified TEXT NOT NULL DEFAULT '', last_checked REAL, last_ok REAL, last_error TEXT NOT NULL DEFAULT ''
        );
        CREATE TABLE IF NOT EXISTS items (
            id TEXT PRIMARY KEY, feed_id TEXT NOT NULL, url TEXT NOT NULL, title TEXT NOT NULL, summary TEXT NOT NULL DEFAULT '',
            author TEXT NOT NULL DEFAULT '', image TEXT NOT NULL DEFAULT '', published REAL NOT NULL, fetched REAL NOT NULL,
            read INTEGER NOT NULL DEFAULT 0, hidden INTEGER NOT NULL DEFAULT 0, record_id TEXT, story TEXT NOT NULL,
            text TEXT NOT NULL DEFAULT '', text_state TEXT NOT NULL DEFAULT '', text_error TEXT NOT NULL DEFAULT '', site TEXT NOT NULL DEFAULT ''
        );
        CREATE INDEX IF NOT EXISTS items_published ON items(published DESC);
        CREATE INDEX IF NOT EXISTS items_story ON items(story);
        CREATE TABLE IF NOT EXISTS watches (id TEXT PRIMARY KEY, name TEXT NOT NULL, words TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS channel_texts (
            record_id TEXT NOT NULL, channel TEXT NOT NULL, text TEXT NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (record_id, channel)
        );
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value REAL NOT NULL);
        """)
        try migrateRadars()
        if try db.query("SELECT 1 FROM meta WHERE key = 'seeded'").isEmpty {
            for f in Self.starters { try add(url: f.0, title: f.1, topic: f.2, kind: f.3) }
            try db.execute("INSERT OR IGNORE INTO meta (key, value) VALUES ('seeded', 1)")
        }
    }

    public static func path(besideDatabase path: String) -> String {
        path == ":memory:" ? path : URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("news.sqlite").path
    }

    /// Checked against the live sites on 2026-12-23.
    static let starters: [(String, String, String, FeedKind)] = [
        ("https://openrouter.ai/api/v1/models", "New AI models", "AI releases", .models),
        ("https://openai.com/news/rss.xml", "OpenAI", "AI releases", .feed),
        ("https://www.anthropic.com/news", "Anthropic", "AI releases", .page),
        ("https://deepmind.google/blog/rss.xml", "Google DeepMind", "AI releases", .feed),
        ("https://blog.google/technology/ai/rss/", "Google AI", "AI releases", .feed),
        ("https://mistral.ai/rss.xml", "Mistral", "AI releases", .feed),
        ("https://huggingface.co/blog/feed.xml", "Hugging Face", "AI releases", .feed),
        ("https://ollama.com/blog/rss.xml", "Ollama", "AI releases", .feed),
        ("https://simonwillison.net/atom/everything/", "Simon Willison", "AI news", .feed),
        ("https://the-decoder.com/feed/", "The Decoder", "AI news", .feed),
        ("https://www.theverge.com/rss/ai-artificial-intelligence/index.xml", "The Verge AI", "AI news", .feed),
        ("https://techcrunch.com/category/artificial-intelligence/feed/", "TechCrunch AI", "AI news", .feed),
        ("https://arstechnica.com/ai/feed/", "Ars Technica AI", "AI news", .feed),
        ("https://www.wired.com/feed/tag/ai/latest/rss", "Wired AI", "AI news", .feed),
        ("https://www.technologyreview.com/feed/", "MIT Technology Review", "Tech", .feed),
        ("https://www.techmeme.com/feed.xml", "Techmeme", "Tech", .feed),
        ("https://hnrss.org/newest?points=150", "Hacker News", "Tech", .feed),
        ("https://feeds.nos.nl/nosnieuwstech", "NOS Tech", "Tech", .feed),
        ("https://www.security.nl/rss/headlines.xml", "Security.NL", "Security", .feed),
        ("https://www.bleepingcomputer.com/feed/", "BleepingComputer", "Security", .feed),
        ("https://advisories.ncsc.nl/rss/advisories", "NCSC advisories", "Security", .feed),
        ("https://autoriteitpersoonsgegevens.nl/rss", "Autoriteit Persoonsgegevens", "Rules", .feed),
        ("https://digital-strategy.ec.europa.eu/en/rss.xml", "EU digital policy", "Rules", .feed),
    ]

    // MARK: Addresses

    /// The same page under different addresses (tracking parameters, fragments, a trailing slash) is one item.
    public static func canonical(_ url: String) -> String {
        guard var c = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)), let host = c.host?.lowercased() else { return url }
        c.fragment = nil
        c.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        c.scheme = "https"
        let tracking: Set<String> = ["fbclid", "gclid", "mc_cid", "mc_eid", "igshid", "ref", "ref_src", "cmpid", "rss", "at_medium", "at_campaign"]
        let kept = (c.queryItems ?? []).filter { !$0.name.lowercased().hasPrefix("utm_") && !tracking.contains($0.name.lowercased()) }
        c.queryItems = kept.isEmpty ? nil : kept
        while c.path.hasSuffix("/") { c.path.removeLast() }
        // arXiv names every revision of a paper separately.
        if c.host == "arxiv.org", let v = c.path.range(of: #"v\d+$"#, options: .regularExpression) { c.path.removeSubrange(v) }
        return c.string ?? url
    }

    /// A stable id from an address (FNV-1a, two lanes): an identifier, not a security measure.
    public static func id(for url: String) -> String {
        func fnv(_ seed: UInt64) -> UInt64 { canonical(url).utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100000001b3 } }
        return [fnv(0xcbf29ce484222325), fnv(0x9ae16a3b2f90404f)].map { String(format: "%016llx", $0) }.joined()
    }

    // MARK: Feeds

    public func feeds() throws -> [Feed] {
        let since = Date().timeIntervalSince1970 - 7 * 86_400
        return try db.query("""
        SELECT f.*, (SELECT COUNT(*) FROM items i WHERE i.feed_id = f.id AND i.published > ?) AS recent
        FROM feeds f ORDER BY f.topic, f.title
        """, [.double(since)]).map { r in
            Feed(id: r["id"]?.string ?? "", url: r["url"]?.string ?? "", title: r["title"]?.string ?? "", topic: r["topic"]?.string ?? "",
                 kind: r["kind"]?.string ?? "feed", enabled: r["enabled"]?.int == 1, lastChecked: Self.date(r["last_checked"]),
                 lastOK: Self.date(r["last_ok"]), lastError: r["last_error"]?.string ?? "", recent: r["recent"]?.int ?? 0, radarOnly: r["radar_only"]?.int == 1)
        }
    }

    @discardableResult
    public func add(url: String, title: String, topic: String, kind: FeedKind, radarOnly: Bool = false) throws -> String {
        let id = Self.id(for: url)
        try db.execute("INSERT OR IGNORE INTO feeds (id, url, title, topic, kind, radar_only) VALUES (?,?,?,?,?,?)",
                       [.text(id), .text(url), .text(title), .text(topic), .text(kind.rawValue), .int(radarOnly ? 1 : 0)])
        return id
    }

    public func update(feed id: String, title: String?, topic: String?, enabled: Bool?) throws {
        if let title, !title.isEmpty { try db.execute("UPDATE feeds SET title = ? WHERE id = ?", [.text(title), .text(id)]) }
        if let topic { try db.execute("UPDATE feeds SET topic = ? WHERE id = ?", [.text(topic), .text(id)]) }
        if let enabled { try db.execute("UPDATE feeds SET enabled = ? WHERE id = ?", [.int(enabled ? 1 : 0), .text(id)]) }
    }

    func validators(_ id: String) throws -> (etag: String, modified: String) {
        let r = try db.query("SELECT etag, modified FROM feeds WHERE id = ?", [.text(id)]).first
        return (r?["etag"]?.string ?? "", r?["modified"]?.string ?? "")
    }

    func checked(_ id: String, error: String?, etag: String? = nil, modified: String? = nil, now: Date = Date()) throws {
        let t = SQLValue.double(now.timeIntervalSince1970)
        if let error {
            try db.execute("UPDATE feeds SET last_checked = ?, last_error = ? WHERE id = ?", [t, .text(error), .text(id)])
        } else {
            try db.execute("""
            UPDATE feeds SET last_checked = ?, last_ok = ?, last_error = '', etag = COALESCE(?, etag), modified = COALESCE(?, modified) WHERE id = ?
            """, [t, t, etag.map { .text($0) } ?? .null, modified.map { .text($0) } ?? .null, .text(id)])
        }
    }

    // MARK: Items

    /// Adds what is new; returns how many items were.
    @discardableResult
    public func ingest(_ items: [ParsedItem], feedID: String, now: Date = Date()) throws -> Int {
        let oldest = now.addingTimeInterval(-Self.keepDays * 86_400)
        return try db.transaction {
            var headlines = try knownHeadlines()
            let known = Set(headlines.map(\.id))
            var added = 0
            for i in items {
                // Some feeds date items ahead; the stream never shows the future.
                let when = min(i.published ?? now, now)
                guard when > oldest else { continue }
                let id = Self.id(for: i.url)
                guard !known.contains(id) else { continue }
                let words = Self.titleWords(i.title)
                // Only another outlet's headline from the same days can be the same story.
                let story = headlines.first {
                    $0.feedID != feedID && abs($0.published - when.timeIntervalSince1970) < 3 * 86_400 && Self.sameStory($0.words, words)
                }?.story ?? id
                try db.execute("""
                INSERT OR IGNORE INTO items (id, feed_id, url, title, summary, author, image, published, fetched, story, deadline, reference)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                """, [.text(id), .text(feedID), .text(i.url), .text(i.title), .text(i.summary), .text(i.author), .text(i.image),
                      .double(when.timeIntervalSince1970), .double(now.timeIntervalSince1970), .text(story),
                      i.deadline.map { .double($0.timeIntervalSince1970) } ?? .null, .text(i.reference)])
                if db.changes > 0 {
                    added += 1
                    headlines.append(Headline(id: id, feedID: feedID, story: story, published: when.timeIntervalSince1970, words: words))
                }
            }
            return added
        }
    }

    private struct Headline { var id: String; var feedID: String; var story: String; var published: Double; var words: Set<String> }

    private func knownHeadlines() throws -> [Headline] {
        try db.query("SELECT id, feed_id, story, published, title FROM items").map {
            Headline(id: $0["id"]?.string ?? "", feedID: $0["feed_id"]?.string ?? "", story: $0["story"]?.string ?? "",
                     published: $0["published"]?.double ?? 0, words: Self.titleWords($0["title"]?.string ?? ""))
        }
    }

    private static let stopWords: Set<String> = ["the", "and", "for", "with", "from", "that", "this", "its", "are", "was", "has", "have", "new", "how",
        "why", "what", "can", "will", "into", "over", "after", "about", "says", "een", "het", "van", "voor", "met", "naar", "door", "bij", "niet", "zijn", "aan", "uit", "ook", "over", "introducing"]

    static func titleWords(_ t: String) -> Set<String> {
        Set(t.lowercased().split { !($0.isLetter || $0.isNumber || $0 == ".") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { ($0.count > 2 || $0.contains { $0.isNumber }) && !stopWords.contains($0) })
    }

    /// Two headlines tell the same story when they share at least three telling words and half of the shorter one.
    static func sameStory(_ a: Set<String>, _ b: Set<String>) -> Bool {
        let shared = a.intersection(b)
        // Version numbers tell releases apart: "GPT-6.1" and "GPT-6.2" are different news.
        let na = a.filter { $0.contains { $0.isNumber } }, nb = b.filter { $0.contains { $0.isNumber } }
        if !na.isEmpty, !nb.isEmpty, na.isDisjoint(with: nb) { return false }
        return shared.count >= 3 && shared.count * 2 >= min(a.count, b.count)
    }

    private static let columns = """
    SELECT i.*, COALESCE(f.title, i.site) AS feed_title, COALESCE(f.topic, '') AS topic FROM items i LEFT JOIN feeds f ON f.id = i.feed_id
    """

    /// The stream, newest first: items of feeds that are switched on.
    public func items(limit: Int = 1500, now: Date = Date()) throws -> [NewsItem] {
        try db.query(Self.columns + " WHERE i.hidden = 0 AND f.enabled = 1 AND f.radar_only = 0 ORDER BY i.published DESC LIMIT ?", [.int(Int64(limit))]).map(Self.item)
    }

    public func item(_ id: String) throws -> NewsItem? {
        try db.query(Self.columns + " WHERE i.id = ?", [.text(id)]).first.map(Self.item)
    }

    /// An item for any address, so a page you paste goes through the same steps as news.
    public func item(forURL url: String) throws -> NewsItem {
        let id = Self.id(for: url)
        let now = SQLValue.double(Date().timeIntervalSince1970)
        try db.execute("INSERT OR IGNORE INTO items (id, feed_id, url, title, published, fetched, story) VALUES (?,'',?,?,?,?,?)",
                       [.text(id), .text(url), .text(URL(string: url)?.host ?? url), now, now, .text(id)])
        return try item(id)!
    }

    public func set(_ id: String, read: Bool? = nil, hidden: Bool? = nil) throws {
        if let read { try db.execute("UPDATE items SET read = ? WHERE id = ?", [.int(read ? 1 : 0), .text(id)]) }
        if let hidden { try db.execute("UPDATE items SET hidden = ? WHERE id = ?", [.int(hidden ? 1 : 0), .text(id)]) }
    }

    public func set(_ id: String, recordID: String?) throws {
        try db.execute("UPDATE items SET record_id = ? WHERE id = ?", [recordID.map { .text($0) } ?? .null, .text(id)])
    }

    public func text(_ id: String) throws -> NewsText {
        let r = try db.query("SELECT text, text_state, text_error, site FROM items WHERE id = ?", [.text(id)]).first
        return NewsText(state: r?["text_state"]?.string ?? "", text: r?["text"]?.string ?? "", site: r?["site"]?.string ?? "",
                        error: r?["text_error"]?.string ?? "")
    }

    public func markWaiting(_ id: String) throws {
        try db.execute("UPDATE items SET text_state = 'waiting', text_error = '' WHERE id = ?", [.text(id)])
    }

    func setText(_ id: String, state: String, article: ReadableArticle? = nil, error: String = "") throws {
        try db.execute("UPDATE items SET text_state = ?, text = ?, text_error = ?, site = ? WHERE id = ?",
                       [.text(state), .text(article?.text ?? ""), .text(error), .text(article?.site ?? ""), .text(id)])
        guard let a = article else { return }
        // A pasted address has only its host as title; the page knows better. Feed items keep the feed's title.
        try db.execute("""
        UPDATE items SET title = CASE WHEN feed_id = '' AND ? != '' THEN ? ELSE title END,
            author = CASE WHEN author = '' THEN ? ELSE author END, image = CASE WHEN image = '' THEN ? ELSE image END,
            summary = CASE WHEN summary = '' THEN ? ELSE summary END,
            published = CASE WHEN feed_id = '' AND ? IS NOT NULL THEN ? ELSE published END WHERE id = ?
        """, [.text(a.title), .text(a.title), .text(a.author), .text(a.image), .text(String(a.summary.prefix(700))),
              a.published.map { .double($0.timeIntervalSince1970) } ?? .null, a.published.map { .double($0.timeIntervalSince1970) } ?? .null, .text(id)])
    }

    public func prune(now: Date = Date()) throws {
        try db.execute("DELETE FROM items WHERE published < ? AND fetched < ? AND record_id IS NULL",
                       [.double(now.timeIntervalSince1970 - Self.keepDays * 86_400), .double(now.timeIntervalSince1970 - 86_400)])
        try pruneSignals(now: now)
    }

    // MARK: Refresh lock

    /// True for the one process that may refresh now; the app and `cortex serve` can run side by side.
    func claimRefresh(minimumAge: TimeInterval, now: Date = Date()) throws -> Bool {
        let t = now.timeIntervalSince1970
        return try db.transaction {
            let busy = try meta("refresh_until") ?? 0
            let last = try meta("refreshed") ?? 0
            if busy > t || t - last < minimumAge { return false }
            try setMeta("refresh_until", t + 180)
            return true
        }
    }

    func finishRefresh(now: Date = Date()) throws {
        try setMeta("refreshed", now.timeIntervalSince1970)
        try setMeta("refresh_until", 0)
    }

    public func refreshState(now: Date = Date()) throws -> (running: Bool, last: Date?) {
        let until = try meta("refresh_until") ?? 0
        return (until > now.timeIntervalSince1970, try meta("refreshed").map { Date(timeIntervalSince1970: $0) })
    }

    private func meta(_ k: String) throws -> Double? { try db.query("SELECT value FROM meta WHERE key = ?", [.text(k)]).first?["value"]?.double }
    func setMeta(_ k: String, _ v: Double) throws {
        try db.execute("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(k), .double(v)])
    }

    // MARK: Watches

    public struct Watch: Codable, Hashable, Sendable { public var id: String; public var name: String; public var words: String }

    public func watches() throws -> [Watch] {
        try db.query("SELECT * FROM watches ORDER BY name COLLATE NOCASE").map {
            Watch(id: $0["id"]?.string ?? "", name: $0["name"]?.string ?? "", words: $0["words"]?.string ?? "")
        }
    }

    public func addWatch(name: String, words: String) throws {
        try db.execute("INSERT INTO watches (id, name, words) VALUES (?,?,?)", [.text(UUID().uuidString.lowercased()), .text(name), .text(words)])
    }

    public func removeWatch(_ id: String) throws { try db.execute("DELETE FROM watches WHERE id = ?", [.text(id)]) }

    // MARK: Channel texts

    public func channelTexts(_ recordID: String) throws -> [String: String] {
        Dictionary(try db.query("SELECT channel, text FROM channel_texts WHERE record_id = ?", [.text(recordID)])
            .map { ($0["channel"]?.string ?? "", $0["text"]?.string ?? "") }, uniquingKeysWith: { $1 })
    }

    /// An empty text goes back to the prepared one.
    public func setChannelText(_ recordID: String, channel: String, text: String) throws {
        if text.isEmpty {
            try db.execute("DELETE FROM channel_texts WHERE record_id = ? AND channel = ?", [.text(recordID), .text(channel)])
        } else {
            try db.execute("""
            INSERT INTO channel_texts (record_id, channel, text, updated_at) VALUES (?,?,?,?)
            ON CONFLICT(record_id, channel) DO UPDATE SET text = excluded.text, updated_at = excluded.updated_at
            """, [.text(recordID), .text(channel), .text(text), .double(Date().timeIntervalSince1970)])
        }
    }

    // MARK: Decoding

    private static func date(_ v: SQLValue?) -> Date? { v?.double.map { Date(timeIntervalSince1970: $0) } }

    private static func item(_ r: SQLRow) -> NewsItem {
        NewsItem(id: r["id"]?.string ?? "", url: r["url"]?.string ?? "", title: r["title"]?.string ?? "", summary: r["summary"]?.string ?? "",
                 author: r["author"]?.string ?? "", image: r["image"]?.string ?? "", published: date(r["published"]) ?? Date(),
                 feedID: r["feed_id"]?.string ?? "", feedTitle: r["feed_title"]?.string ?? "", topic: r["topic"]?.string ?? "",
                 read: r["read"]?.int == 1, hidden: r["hidden"]?.int == 1, recordID: r["record_id"]?.string, story: r["story"]?.string ?? "")
    }
}
