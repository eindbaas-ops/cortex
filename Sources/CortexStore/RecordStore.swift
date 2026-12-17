import CortexDomain
import Foundation

/// All persistence for CORTEX. This is the one API the app, the CLI and future
/// agents/integrations use, so domain rules live here rather than in the UI.
public final class RecordStore {
    public let db: SQLiteDatabase
    /// Called after every write. The UI uses it to refresh.
    public var onChange: (() -> Void)?

    public static let schemaVersion = 1

    public init(path: String) throws {
        db = try SQLiteDatabase(path: path)
        try migrate()
    }

    public static func inMemory() throws -> RecordStore { try RecordStore(path: ":memory:") }

    /// `~/Library/Application Support/Cortex/cortex.sqlite`, overridable with `CORTEX_DB`.
    public static func defaultPath() throws -> String {
        if let env = ProcessInfo.processInfo.environment["CORTEX_DB"], !env.isEmpty { return env }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cortex", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cortex.sqlite").path
    }

    // MARK: Schema

    private func migrate() throws {
        let version = try db.query("PRAGMA user_version").first?["user_version"]?.int ?? 0
        if version < 1 {
            try db.executeScript("""
            CREATE TABLE IF NOT EXISTS records (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                body TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT '',
                priority INTEGER NOT NULL DEFAULT 0,
                due_date REAL,
                fields TEXT NOT NULL DEFAULT '{}',
                pinned INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS records_kind ON records(kind, updated_at DESC);
            CREATE INDEX IF NOT EXISTS records_due ON records(due_date) WHERE due_date IS NOT NULL;
            CREATE TABLE IF NOT EXISTS tags (
                id INTEGER PRIMARY KEY,
                name TEXT NOT NULL UNIQUE COLLATE NOCASE
            );
            CREATE TABLE IF NOT EXISTS record_tags (
                record_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
                tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
                PRIMARY KEY (record_id, tag_id)
            );
            CREATE TABLE IF NOT EXISTS links (
                id TEXT PRIMARY KEY,
                from_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
                to_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,
                relation TEXT NOT NULL,
                created_at REAL NOT NULL,
                UNIQUE (from_id, to_id, relation)
            );
            CREATE INDEX IF NOT EXISTS links_to ON links(to_id);
            CREATE VIRTUAL TABLE IF NOT EXISTS records_fts USING fts5(
                record_id UNINDEXED, title, body, extra,
                tokenize = 'unicode61 remove_diacritics 2'
            );
            PRAGMA user_version = 1;
            """)
        }
    }

    // MARK: Records

    @discardableResult
    public func save(_ record: Record, touch: Bool = true) throws -> Record {
        var r = record
        r.tags = Record.normalise(tags: r.tags)
        if touch { r.updatedAt = Date() }
        let fieldsJSON = String(data: try JSONEncoder().encode(r.fields.filter { !$0.value.isEmpty }), encoding: .utf8) ?? "{}"
        try db.transaction {
            try db.execute("""
            INSERT INTO records (id, kind, title, body, status, priority, due_date, fields, pinned, created_at, updated_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET kind=excluded.kind, title=excluded.title, body=excluded.body,
                status=excluded.status, priority=excluded.priority, due_date=excluded.due_date,
                fields=excluded.fields, pinned=excluded.pinned, updated_at=excluded.updated_at
            """, [
                .text(r.id), .text(r.kind.rawValue), .text(r.title), .text(r.body), .text(r.status),
                .int(Int64(r.priority)), r.dueDate.map { .double($0.timeIntervalSince1970) } ?? .null,
                .text(fieldsJSON), .int(r.pinned ? 1 : 0),
                .double(r.createdAt.timeIntervalSince1970), .double(r.updatedAt.timeIntervalSince1970),
            ])
            try setTags(r.tags, for: r.id)
            try db.execute("DELETE FROM records_fts WHERE record_id = ?", [.text(r.id)])
            let extra = ([r.kind.title, r.status] + r.fields.values + r.tags).joined(separator: " ")
            try db.execute("INSERT INTO records_fts (record_id, title, body, extra) VALUES (?,?,?,?)",
                           [.text(r.id), .text(r.title), .text(r.body), .text(extra)])
        }
        onChange?()
        return r
    }

    private func setTags(_ tags: [String], for id: RecordID) throws {
        try db.execute("DELETE FROM record_tags WHERE record_id = ?", [.text(id)])
        for tag in tags {
            try db.execute("INSERT OR IGNORE INTO tags (name) VALUES (?)", [.text(tag)])
            try db.execute("""
            INSERT OR IGNORE INTO record_tags (record_id, tag_id) SELECT ?, id FROM tags WHERE name = ?
            """, [.text(id), .text(tag)])
        }
        try db.execute("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM record_tags)")
    }

    public func delete(_ id: RecordID) throws {
        try db.transaction {
            try db.execute("DELETE FROM records WHERE id = ?", [.text(id)])
            try db.execute("DELETE FROM records_fts WHERE record_id = ?", [.text(id)])
            try db.execute("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM record_tags)")
        }
        onChange?()
    }

    public func record(_ id: RecordID) throws -> Record? {
        try fetch("SELECT * FROM records WHERE id = ?", [.text(id)]).first
    }

    public struct Filter: Sendable {
        public var kinds: [RecordKind]?
        public var tag: String?
        public var includeDone: Bool
        public var limit: Int?

        public init(kinds: [RecordKind]? = nil, tag: String? = nil, includeDone: Bool = true, limit: Int? = nil) {
            self.kinds = kinds
            self.tag = tag
            self.includeDone = includeDone
            self.limit = limit
        }
    }

    /// Pinned first, then most recently updated.
    public func records(_ filter: Filter = Filter()) throws -> [Record] {
        var sql = "SELECT r.* FROM records r"
        var clauses: [String] = []
        var params: [SQLValue] = []
        if let tag = filter.tag {
            sql += " JOIN record_tags rt ON rt.record_id = r.id JOIN tags t ON t.id = rt.tag_id"
            clauses.append("t.name = ?")
            params.append(.text(tag))
        }
        if let kinds = filter.kinds {
            guard !kinds.isEmpty else { return [] }
            clauses.append("r.kind IN (\(kinds.map { _ in "?" }.joined(separator: ",")))")
            params += kinds.map { .text($0.rawValue) }
        }
        if !clauses.isEmpty { sql += " WHERE " + clauses.joined(separator: " AND ") }
        sql += " ORDER BY r.pinned DESC, r.updated_at DESC"
        var result = try fetch(sql, params)
        if !filter.includeDone { result.removeAll(where: \.isDone) }
        if let limit = filter.limit { result = Array(result.prefix(limit)) }
        return result
    }

    public func records(kind: RecordKind) throws -> [Record] { try records(Filter(kinds: [kind])) }

    public func count(kind: RecordKind) throws -> Int {
        try db.query("SELECT COUNT(*) AS n FROM records WHERE kind = ?", [.text(kind.rawValue)]).first?["n"]?.int ?? 0
    }

    // MARK: Search

    /// Full-text search with prefix matching. Supports `#tag` and `kind:<kind>` filters,
    /// e.g. `grid #energy kind:tender`.
    public func search(_ query: String, kinds: [RecordKind]? = nil, limit: Int = 200) throws -> [Record] {
        var terms: [String] = []
        var tag: String?
        var kindFilter = kinds
        for token in query.split(separator: " ").map(String.init) {
            if token.hasPrefix("#"), token.count > 1 {
                tag = String(token.dropFirst()).lowercased()
            } else if token.lowercased().hasPrefix("kind:"), let k = RecordKind(loose: String(token.dropFirst(5))) {
                kindFilter = [k]
            } else {
                let cleaned = token.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
                    .replacingOccurrences(of: "-", with: " ")
                terms += cleaned.split(separator: " ").map(String.init)
            }
        }
        if terms.isEmpty {
            return try records(Filter(kinds: kindFilter, tag: tag, limit: limit))
        }
        let match = terms.map { "\"\($0)\"*" }.joined(separator: " ")
        let ranked = try db.query(
            "SELECT record_id FROM records_fts WHERE records_fts MATCH ? ORDER BY bm25(records_fts, 0, 10.0, 1.0, 3.0) LIMIT ?",
            [.text(match), .int(Int64(limit * 2))]
        ).compactMap { $0["record_id"]?.string }
        guard !ranked.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: try fetch(
            "SELECT * FROM records WHERE id IN (\(ranked.map { _ in "?" }.joined(separator: ",")))",
            ranked.map { .text($0) }
        ).map { ($0.id, $0) })
        return ranked.compactMap { byID[$0] }
            .filter { r in kindFilter.map { $0.contains(r.kind) } ?? true }
            .filter { r in tag.map { r.tags.contains($0) } ?? true }
            .prefix(limit).map { $0 }
    }

    // MARK: Tags

    public func allTags() throws -> [(name: String, count: Int)] {
        try db.query("""
        SELECT t.name AS name, COUNT(rt.record_id) AS n FROM tags t
        JOIN record_tags rt ON rt.tag_id = t.id GROUP BY t.id ORDER BY n DESC, t.name
        """).compactMap { row in row["name"]?.string.map { ($0, row["n"]?.int ?? 0) } }
    }

    // MARK: Relationships

    @discardableResult
    public func link(_ fromID: RecordID, to toID: RecordID, as relation: Relation = .related) throws -> Link? {
        guard fromID != toID else { return nil }
        let link = Link(fromID: fromID, toID: toID, relation: relation)
        try db.execute("""
        INSERT OR IGNORE INTO links (id, from_id, to_id, relation, created_at) VALUES (?,?,?,?,?)
        """, [.text(link.id), .text(fromID), .text(toID), .text(relation.rawValue), .double(link.createdAt.timeIntervalSince1970)])
        guard db.changes > 0 else { return nil }
        onChange?()
        return link
    }

    public func unlink(_ linkID: String) throws {
        try db.execute("DELETE FROM links WHERE id = ?", [.text(linkID)])
        onChange?()
    }

    public func links() throws -> [Link] {
        try db.query("SELECT * FROM links").compactMap(Self.decodeLink)
    }

    /// Every record linked to `id`, in either direction.
    public func connections(of id: RecordID) throws -> [Connection] {
        let rows = try db.query("SELECT * FROM links WHERE from_id = ? OR to_id = ? ORDER BY created_at", [.text(id), .text(id)])
        let links = rows.compactMap(Self.decodeLink)
        let otherIDs = links.map { $0.fromID == id ? $0.toID : $0.fromID }
        guard !otherIDs.isEmpty else { return [] }
        let others = Dictionary(uniqueKeysWithValues: try fetch(
            "SELECT * FROM records WHERE id IN (\(otherIDs.map { _ in "?" }.joined(separator: ",")))",
            otherIDs.map { .text($0) }
        ).map { ($0.id, $0) })
        return links.compactMap { link in
            let outgoing = link.fromID == id
            guard let other = others[outgoing ? link.toID : link.fromID] else { return nil }
            return Connection(link: link, other: other, outgoing: outgoing)
        }
    }

    /// Records that are not yet connected to anything: candidates for triage.
    public func unconnected(limit: Int = 50) throws -> [Record] {
        try fetch("""
        SELECT * FROM records WHERE id NOT IN (SELECT from_id FROM links UNION SELECT to_id FROM links)
        ORDER BY updated_at DESC LIMIT ?
        """, [.int(Int64(limit))])
    }

    // MARK: Dashboard

    public struct Dashboard: Sendable {
        public var objectives: [Record] = []
        public var projects: [Record] = []
        public var nextActions: [Record] = []
        public var deadlines: [Record] = []
        public var inbox: [Record] = []
        public var pipeline: [Record] = []
        public var experiments: [Record] = []
        public var learning: [Record] = []
        public var recent: [Record] = []
        public var totalRecords = 0
        public init() {}
    }

    public func dashboard(now: Date = Date(), horizonDays: Int = 45) throws -> Dashboard {
        var d = Dashboard()
        d.objectives = try records(Filter(kinds: [.objective], includeDone: false))
        d.projects = try records(Filter(kinds: [.project], includeDone: false)).filter { $0.status != "On hold" }
        d.nextActions = try records(Filter(kinds: [.action], includeDone: false))
            .filter { $0.status == "Next" }
            .sorted(by: Self.urgency)
        let horizon = now.addingTimeInterval(Double(horizonDays) * 86_400)
        d.deadlines = try fetch("""
        SELECT * FROM records WHERE due_date IS NOT NULL AND due_date <= ? ORDER BY due_date
        """, [.double(horizon.timeIntervalSince1970)]).filter { !$0.isDone }
        d.inbox = try records(Filter(kinds: [.note], includeDone: false, limit: 12))
        d.pipeline = try records(Filter(kinds: [.opportunity, .tender, .consultation], includeDone: false))
            .sorted(by: Self.urgency)
        d.experiments = try records(Filter(kinds: [.experiment, .hypothesis], includeDone: false))
            .filter { $0.status == "Running" || $0.status == "Testing" }
        d.learning = try records(Filter(kinds: [.course, .certification], includeDone: false))
            .filter { $0.status != "Planned" }
        d.recent = try records(Filter(limit: 10))
        d.totalRecords = try db.query("SELECT COUNT(*) AS n FROM records").first?["n"]?.int ?? 0
        return d
    }

    /// Higher priority first, then earliest due date, then most recently touched.
    public static func urgency(_ a: Record, _ b: Record) -> Bool {
        if a.priority != b.priority { return a.priority > b.priority }
        switch (a.dueDate, b.dueDate) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.updatedAt > b.updatedAt
        }
    }

    // MARK: Decoding

    private func fetch(_ sql: String, _ params: [SQLValue] = []) throws -> [Record] {
        var records = try db.query(sql, params).compactMap(Self.decodeRecord)
        guard !records.isEmpty else { return records }
        let ids = records.map(\.id)
        var tagsByID: [RecordID: [String]] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 500).map({ Array(ids[$0..<min($0 + 500, ids.count)]) }) {
            let rows = try db.query("""
            SELECT rt.record_id AS rid, t.name AS name FROM record_tags rt JOIN tags t ON t.id = rt.tag_id
            WHERE rt.record_id IN (\(chunk.map { _ in "?" }.joined(separator: ","))) ORDER BY t.name
            """, chunk.map { .text($0) })
            for row in rows {
                if let rid = row["rid"]?.string, let name = row["name"]?.string { tagsByID[rid, default: []].append(name) }
            }
        }
        for i in records.indices { records[i].tags = tagsByID[records[i].id] ?? [] }
        return records
    }

    private static func decodeRecord(_ row: SQLRow) -> Record? {
        guard let id = row["id"]?.string, let kindRaw = row["kind"]?.string,
              let kind = RecordKind(rawValue: kindRaw) else { return nil }
        let fields = (row["fields"]?.string?.data(using: .utf8))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        return Record(
            id: id, kind: kind,
            title: row["title"]?.string ?? "",
            body: row["body"]?.string ?? "",
            status: row["status"]?.string,
            priority: row["priority"]?.int ?? 0,
            dueDate: row["due_date"]?.double.map { Date(timeIntervalSince1970: $0) },
            fields: fields,
            pinned: (row["pinned"]?.int ?? 0) != 0,
            createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0),
            updatedAt: Date(timeIntervalSince1970: row["updated_at"]?.double ?? 0)
        )
    }

    private static func decodeLink(_ row: SQLRow) -> Link? {
        guard let id = row["id"]?.string, let from = row["from_id"]?.string, let to = row["to_id"]?.string else { return nil }
        return Link(id: id, fromID: from, toID: to,
                    relation: Relation(rawValue: row["relation"]?.string ?? "") ?? .related,
                    createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0))
    }
}
