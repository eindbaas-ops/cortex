import CortexStore
import Foundation

/// A standing question with its own sources and words. What its sources bring in and its words match becomes a signal.
public struct Radar: Codable, Hashable, Sendable, Identifiable {
    /// A place without a feed, or one that refuses automatic readers: a link to look at by hand.
    public struct Place: Codable, Hashable, Sendable {
        public var title: String
        public var url: String
        public init(title: String, url: String) { self.title = title; self.url = url }
    }
    public var id: String
    public var name: String
    /// What the radar is looking for, in your own words.
    public var question: String
    /// Comma-separated. One telling word is enough; of the ordinary words it takes two.
    public var strong: String
    public var words: String
    /// Anything with one of these is left out.
    public var without: String
    public var places: [Place]
    public var feeds: [String]

    public init(id: String, name: String, question: String = "", strong: String = "", words: String = "", without: String = "",
                places: [Place] = [], feeds: [String] = []) {
        self.id = id; self.name = name; self.question = question; self.strong = strong; self.words = words; self.without = without
        self.places = places; self.feeds = feeds
    }
}

/// One finding on a radar, waiting for you to decide what it is.
public struct Signal: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case new, research, opportunity, dismissed }
    public var id: String
    public var radar: String
    public var itemID: String?
    public var url: String
    public var title: String
    public var summary: String
    public var source: String
    public var published: Date?
    public var found: Date
    public var deadline: Date?
    /// The closing date before a correction moved it.
    public var movedFrom: Date?
    /// The radar's words that were found in it.
    public var matched: [String]
    /// Written by whoever researched the finding; empty for what a feed brought in.
    public var why: String
    public var next: String
    public var uncertain: String
    public var state: State
    public var recordID: String?
    public var rank: Double
}

/// A file with radars and researched findings, so they can be prepared elsewhere and brought in.
public struct RadarPack: Codable, Sendable {
    public struct Feed: Codable, Sendable { public var url: String; public var title: String; public var kind: String? }
    public struct Finding: Codable, Sendable {
        public var url: String
        public var title: String
        public var source: String?
        public var published: String?
        public var deadline: String?
        /// The case it belongs to ("tenderned:629666"), so that later corrections move its closing date.
        public var reference: String?
        public var why: String?
        public var next: String?
        public var uncertain: String?
    }
    public struct Entry: Codable, Sendable {
        public var id: String
        public var name: String
        public var question: String?
        public var strong: [String]?
        public var words: [String]?
        public var without: [String]?
        public var places: [Radar.Place]?
        public var feeds: [Feed]?
        /// Follow every News source of this topic as well.
        public var topics: [String]?
        /// Most important first.
        public var findings: [Finding]?
    }
    public var radars: [Entry]
}

/// Finds a radar's words in a text as whole words, so "AI" is not found in "maintain". A word that ends in * also
/// finds what continues it, which Dutch compounds need: "informatiebeheer*".
public struct WordMatcher {
    private struct Word { var shown: String; var parts: [String]; var open: Bool }
    private let strong: [Word], words: [Word], without: [Word]

    public init(_ r: Radar) { strong = Self.list(r.strong); words = Self.list(r.words); without = Self.list(r.without) }

    private static func list(_ s: String) -> [Word] {
        s.split(separator: ",").compactMap {
            let t = $0.trimmingCharacters(in: .whitespaces)
            let parts = tokens(t)
            return parts.isEmpty ? nil : Word(shown: t.hasSuffix("*") ? String(t.dropLast()) : t, parts: parts, open: t.hasSuffix("*"))
        }
    }

    static func tokens(_ s: String) -> [String] {
        s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    private static func has(_ w: Word, _ t: [String], _ set: Set<String>) -> Bool {
        if w.parts.count == 1 { return w.open ? t.contains { $0.hasPrefix(w.parts[0]) } : set.contains(w.parts[0]) }
        guard t.count >= w.parts.count else { return false }
        return (0...(t.count - w.parts.count)).contains { at in
            w.parts.indices.allSatisfy { n in
                w.open && n == w.parts.count - 1 ? t[at + n].hasPrefix(w.parts[n]) : t[at + n] == w.parts[n]
            }
        }
    }

    /// Nil when it is not for this radar. A radar without words takes everything its sources bring.
    public func match(title: String, text: String) -> (score: Double, matched: [String])? {
        let head = Self.tokens(title), all = head + Self.tokens(text), inHead = Set(head), inAll = Set(all)
        if without.contains(where: { Self.has($0, all, inAll) }) { return nil }
        if strong.isEmpty, words.isEmpty { return (1, []) }
        var score = 0.0, found: [String] = [], telling = false, ordinary = 0
        for (list, weight) in [(strong, 2.0), (words, 1.0)] {
            for w in list where Self.has(w, all, inAll) {
                score += Self.has(w, head, inHead) ? weight * 2 : weight
                found.append(w.shown)
                if weight > 1 { telling = true } else { ordinary += 1 }
            }
        }
        return telling || ordinary > 1 ? (min(score, 10), found) : nil
    }
}

extension NewsStore {
    /// Tables and columns added after the first version of `news.sqlite`.
    func migrateRadars() throws {
        func add(_ column: String, to table: String, _ type: String) throws {
            guard try !db.query("PRAGMA table_info(\(table))").contains(where: { $0["name"]?.string == column }) else { return }
            try db.execute("ALTER TABLE \(table) ADD COLUMN \(column) \(type)")
        }
        try add("deadline", to: "items", "REAL")
        try add("reference", to: "items", "TEXT NOT NULL DEFAULT ''")
        try add("radar_only", to: "feeds", "INTEGER NOT NULL DEFAULT 0")
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS radars (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, question TEXT NOT NULL DEFAULT '', strong TEXT NOT NULL DEFAULT '',
            words TEXT NOT NULL DEFAULT '', without TEXT NOT NULL DEFAULT '', places TEXT NOT NULL DEFAULT '[]',
            position INTEGER NOT NULL DEFAULT 0, scanned REAL NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS radar_feeds (radar_id TEXT NOT NULL, feed_id TEXT NOT NULL, PRIMARY KEY (radar_id, feed_id));
        CREATE TABLE IF NOT EXISTS signals (
            id TEXT PRIMARY KEY, radar_id TEXT NOT NULL, item_id TEXT, story TEXT NOT NULL DEFAULT '', url TEXT NOT NULL, title TEXT NOT NULL,
            summary TEXT NOT NULL DEFAULT '', source TEXT NOT NULL DEFAULT '', published REAL, found REAL NOT NULL, deadline REAL,
            score REAL NOT NULL DEFAULT 0, matched TEXT NOT NULL DEFAULT '', why TEXT NOT NULL DEFAULT '', next TEXT NOT NULL DEFAULT '',
            uncertain TEXT NOT NULL DEFAULT '', researched INTEGER NOT NULL DEFAULT 0, state TEXT NOT NULL DEFAULT 'new', record_id TEXT,
            reference TEXT NOT NULL DEFAULT '', dated REAL, was REAL
        );
        CREATE INDEX IF NOT EXISTS signals_radar ON signals(radar_id, state);
        """)
    }

    // MARK: Radars

    public func radars() throws -> [Radar] {
        let feeds = Dictionary(grouping: try db.query("SELECT radar_id, feed_id FROM radar_feeds")) { $0["radar_id"]?.string ?? "" }
        return try db.query("SELECT * FROM radars ORDER BY position, name COLLATE NOCASE").map { r in
            let id = r["id"]?.string ?? ""
            return Radar(id: id, name: r["name"]?.string ?? "", question: r["question"]?.string ?? "", strong: r["strong"]?.string ?? "",
                         words: r["words"]?.string ?? "", without: r["without"]?.string ?? "",
                         places: (try? JSONDecoder().decode([Radar.Place].self, from: Data((r["places"]?.string ?? "[]").utf8))) ?? [],
                         feeds: (feeds[id] ?? []).compactMap { $0["feed_id"]?.string })
        }
    }

    /// Creates or changes a radar. Its undecided finds are looked up again with the new words; decisions and researched findings stay.
    public func save(_ r: Radar) throws {
        let places = String(decoding: try JSONEncoder().encode(r.places), as: UTF8.self)
        try db.transaction {
            try db.execute("""
            INSERT INTO radars (id, name, question, strong, words, without, places, position)
            VALUES (?,?,?,?,?,?,?,(SELECT COALESCE(MAX(position), 0) + 1 FROM radars))
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, question = excluded.question, strong = excluded.strong,
                words = excluded.words, without = excluded.without, places = excluded.places
            """, [.text(r.id), .text(r.name), .text(r.question), .text(r.strong), .text(r.words), .text(r.without), .text(places)])
            try db.execute("DELETE FROM radar_feeds WHERE radar_id = ?", [.text(r.id)])
            for f in Set(r.feeds) { try db.execute("INSERT INTO radar_feeds (radar_id, feed_id) VALUES (?,?)", [.text(r.id), .text(f)]) }
            try lookAgain(r.id)
        }
        try scanRadars()
    }

    public func removeRadar(_ id: String) throws {
        try db.transaction {
            for t in ["radar_feeds", "signals"] { try db.execute("DELETE FROM \(t) WHERE radar_id = ?", [.text(id)]) }
            try db.execute("DELETE FROM radars WHERE id = ?", [.text(id)])
            // A source that only served this radar has nobody left to read it.
            try db.execute("UPDATE feeds SET enabled = 0 WHERE radar_only = 1 AND id NOT IN (SELECT feed_id FROM radar_feeds)")
        }
    }

    public func attach(feed: String, to radar: String) throws {
        try db.transaction {
            try db.execute("INSERT OR IGNORE INTO radar_feeds (radar_id, feed_id) VALUES (?,?)", [.text(radar), .text(feed)])
            try lookAgain(radar)
        }
        try scanRadars()
    }

    private func lookAgain(_ radar: String) throws {
        try db.execute("DELETE FROM signals WHERE radar_id = ? AND state = 'new' AND researched = 0", [.text(radar)])
        try db.execute("UPDATE radars SET scanned = 0 WHERE id = ?", [.text(radar)])
    }

    // MARK: Signals

    private static func signalID(_ radar: String, _ url: String) -> String { radar + "-" + id(for: url) }

    /// Turns what came in since the last look into signals.
    public func scanRadars(now: Date = Date()) throws {
        try db.transaction {
            for r in try radars() where !r.feeds.isEmpty {
                let from = try db.query("SELECT scanned FROM radars WHERE id = ?", [.text(r.id)]).first?["scanned"]?.double ?? 0
                let marks = r.feeds.map { _ in "?" }.joined(separator: ",")
                let rows = try db.query("""
                SELECT i.id, i.url, i.title, i.summary, i.published, i.fetched, i.story, i.deadline, i.reference, f.title AS source
                FROM items i JOIN feeds f ON f.id = i.feed_id WHERE f.enabled = 1 AND i.hidden = 0 AND i.fetched >= ? AND f.id IN (\(marks)) ORDER BY i.published
                """, [.double(from)] + r.feeds.map { .text($0) })
                let matcher = WordMatcher(r)
                // The same news from a second outlet is not a second signal.
                var stories = Set(try db.query("SELECT story FROM signals WHERE radar_id = ? AND story != ''", [.text(r.id)]).compactMap { $0["story"]?.string })
                var latest = from
                for i in rows {
                    latest = max(latest, i["fetched"]?.double ?? 0)
                    let title = i["title"]?.string ?? "", summary = i["summary"]?.string ?? "", url = i["url"]?.string ?? ""
                    let story = i["story"]?.string ?? ""
                    let ref = i["reference"]?.string ?? ""
                    if !ref.isEmpty, let known = try db.query("SELECT id, deadline, dated FROM signals WHERE radar_id = ? AND reference = ?", [.text(r.id), .text(ref)]).first {
                        // A later notice about the same case: only its closing date matters.
                        let at = i["published"]?.double ?? 0
                        if let new = i["deadline"]?.double, at > known["dated"]?.double ?? 0 {
                            let old = known["deadline"]?.double
                            try db.execute("UPDATE signals SET deadline = ?, dated = ?, was = CASE WHEN ? THEN deadline ELSE was END, item_id = ? WHERE id = ?",
                                           [.double(new), .double(at), .int(old.map { abs($0 - new) >= 86_400 } == true ? 1 : 0), .text(i["id"]?.string ?? ""), .text(known["id"]?.string ?? "")])
                        }
                        continue
                    }
                    if let d = i["deadline"]?.double, d < now.timeIntervalSince1970 { continue }
                    guard let m = matcher.match(title: title, text: summary), !stories.contains(story) else { continue }
                    stories.insert(story)
                    try db.execute("""
                    INSERT INTO signals (id, radar_id, item_id, story, url, title, summary, source, published, found, deadline, score, matched, reference, dated)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET item_id = excluded.item_id, story = excluded.story, matched = excluded.matched,
                        summary = excluded.summary, deadline = COALESCE(signals.deadline, excluded.deadline)
                    """, [.text(Self.signalID(r.id, url)), .text(r.id), .text(i["id"]?.string ?? ""), .text(story), .text(url), .text(title),
                          .text(summary), .text(i["source"]?.string ?? ""), i["published"] ?? .null, .double(now.timeIntervalSince1970),
                          i["deadline"] ?? .null, .double(m.score), .text(m.matched.joined(separator: ", ")), .text(ref), i["published"] ?? .null])
                }
                try db.execute("UPDATE radars SET scanned = ? WHERE id = ?", [.double(latest), .text(r.id)])
            }
        }
    }

    /// Most relevant and most urgent first; what has closed goes last.
    public func signals(now: Date = Date()) throws -> [Signal] {
        try db.query("SELECT * FROM signals").map { r in
            func date(_ k: String) -> Date? { r[k]?.double.map { Date(timeIntervalSince1970: $0) } }
            let score = r["score"]?.double ?? 0, researched = r["researched"]?.int == 1
            var rank = researched ? 10 + score / 10 : score
            if let d = date("deadline") {
                let days = d.timeIntervalSince(now) / 86_400
                rank += days < 0 ? -100 : days <= 7 ? 4 : days <= 21 ? 2 : days <= 45 ? 1 : 0
            } else if !researched, let p = date("published") {
                rank -= min(5, now.timeIntervalSince(p) / 86_400 * 0.2)
            }
            return Signal(id: r["id"]?.string ?? "", radar: r["radar_id"]?.string ?? "", itemID: r["item_id"]?.string, url: r["url"]?.string ?? "",
                          title: r["title"]?.string ?? "", summary: r["summary"]?.string ?? "", source: r["source"]?.string ?? "",
                          published: date("published"), found: date("found") ?? now, deadline: date("deadline"), movedFrom: date("was"),
                          matched: (r["matched"]?.string ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
                          why: r["why"]?.string ?? "", next: r["next"]?.string ?? "", uncertain: r["uncertain"]?.string ?? "",
                          state: Signal.State(rawValue: r["state"]?.string ?? "") ?? .new, recordID: r["record_id"]?.string, rank: rank)
        }.sorted { ($0.rank, $0.published ?? $0.found) > ($1.rank, $1.published ?? $1.found) }
    }

    public func signal(_ id: String) throws -> Signal? { try signals().first { $0.id == id } }

    public func decide(_ id: String, _ state: Signal.State, recordID: String? = nil) throws {
        try db.execute("UPDATE signals SET state = ?, record_id = ? WHERE id = ?", [.text(state.rawValue), recordID.map { .text($0) } ?? .null, .text(id)])
    }

    /// Undecided finds leave with the news they came from, unless their deadline is still ahead. Researched findings stay until decided.
    func pruneSignals(now: Date) throws {
        try db.execute("""
        DELETE FROM signals WHERE state = 'new' AND researched = 0 AND item_id NOT IN (SELECT id FROM items) AND (deadline IS NULL OR deadline < ?)
        """, [.double(now.timeIntervalSince1970)])
    }

    // MARK: Bringing radars in

    /// Adds or updates the radars in a file. What you decided about a finding is kept. Returns the counts and the sources that are new.
    public func importRadars(_ data: Data, now: Date = Date()) throws -> (radars: Int, findings: Int, newFeeds: [String]) {
        let pack = try JSONDecoder().decode(RadarPack.self, from: data)
        var findings = 0, newFeeds: [String] = []
        for e in pack.radars {
            guard !e.id.isEmpty, e.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { throw RadarProblem.id(e.id) }
            for f in e.feeds ?? [] {
                guard let u = URL(string: f.url), NewsFetcher.isPublic(u) else { throw RadarProblem.address(f.url) }
                guard f.kind == nil || FeedKind(rawValue: f.kind!) != nil else { throw RadarProblem.kind(f.kind!) }
            }
            for f in e.findings ?? [] {
                guard let u = URL(string: f.url), NewsFetcher.isPublic(u) else { throw RadarProblem.address(f.url) }
                for d in [f.published, f.deadline].compactMap({ $0 }) where FeedDate.parse(d) == nil { throw RadarProblem.date(d) }
            }
        }
        let known = Set(try feeds().map(\.id))
        for e in pack.radars {
            var ids: [String] = []
            for f in e.feeds ?? [] {
                let id = Self.id(for: f.url)
                if !known.contains(id), !newFeeds.contains(id) {
                    try add(url: f.url, title: f.title, topic: e.name, kind: f.kind.flatMap(FeedKind.init) ?? .feed, radarOnly: true)
                    newFeeds.append(id)
                }
                ids.append(id)
            }
            for t in e.topics ?? [] { ids += try feeds().filter { $0.topic == t && !$0.radarOnly }.map(\.id) }
            try save(Radar(id: e.id, name: e.name, question: e.question ?? "", strong: (e.strong ?? []).joined(separator: ", "),
                           words: (e.words ?? []).joined(separator: ", "), without: (e.without ?? []).joined(separator: ", "),
                           places: e.places ?? [], feeds: ids))
            for (n, f) in (e.findings ?? []).enumerated() {
                /// A closing day without an hour lasts until that day is over.
                func date(_ s: String?, closing: Bool = false) -> SQLValue {
                    s.flatMap(FeedDate.parse).map { .double($0.timeIntervalSince1970 + (closing && s!.count == 10 ? 86_399 : 0)) } ?? .null
                }
                try db.execute("""
                INSERT INTO signals (id, radar_id, url, title, source, published, found, deadline, score, why, next, uncertain, reference, researched)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,1)
                ON CONFLICT(id) DO UPDATE SET title = excluded.title, source = excluded.source, published = excluded.published,
                    deadline = CASE WHEN signals.dated IS NULL THEN excluded.deadline ELSE signals.deadline END, score = excluded.score, why = excluded.why, next = excluded.next,
                    uncertain = excluded.uncertain, reference = excluded.reference, researched = 1
                """, [.text(Self.signalID(e.id, f.url)), .text(e.id), .text(f.url), .text(f.title), .text(f.source ?? URL(string: f.url)?.host ?? ""),
                      date(f.published), .double(now.timeIntervalSince1970), date(f.deadline, closing: true), .double(Double(max(0, 10 - n))),
                      .text(f.why ?? ""), .text(f.next ?? ""), .text(f.uncertain ?? ""), .text(f.reference ?? "")])
                findings += 1
            }
        }
        // New sources are read at the next check (every five minutes), not only when the half hour is over.
        if !newFeeds.isEmpty { try setMeta("refreshed", 0) }
        return (pack.radars.count, findings, newFeeds)
    }
}

public enum RadarProblem: Error, CustomStringConvertible {
    case id(String), address(String), kind(String), date(String)
    public var description: String {
        switch self {
        case .id(let s): "A radar's id must be letters and numbers only: “\(s)”."
        case .address(let s): "Not a public web address: \(s)"
        case .kind(let s): "Unknown kind of source: \(s)"
        case .date(let s): "Unreadable date: \(s)"
        }
    }
}
