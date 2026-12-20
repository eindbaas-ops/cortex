import CortexDomain
import Foundation

public enum StoreError: Error, CustomStringConvertible, Equatable {
    /// Someone else (the CLI, an agent, another window) saved the record after it was loaded.
    case conflict(current: Record)
    /// A manuscript status that only the approval or publishing workflow may set.
    case workflow(String)
    case notFound(String)
    case invalid(String)

    public var description: String {
        switch self {
        case .conflict(let r): "“\(r.displayTitle)” was changed elsewhere (now version \(r.version)). Reload it before saving."
        case .workflow(let m), .notFound(let m), .invalid(let m): m
        }
    }
}

/// All persistence for CORTEX. This is the one API the app, the CLI and agents use,
/// so domain rules (versioning, revision history, the publication workflow) live here.
public final class RecordStore {
    public let db: SQLiteDatabase
    /// Called after every write. The UI uses it to refresh.
    public var onChange: (() -> Void)?
    /// Recorded as the author of revisions: `user`, `cli`, `agent:<name>`.
    public var actor = "user"
    /// Minimum seconds between automatic history snapshots of one record while it is being edited.
    public var revisionInterval: TimeInterval = 300
    public let attachmentsDirectory: URL
    /// Set when opening this database required a migration; the copy made beforehand.
    public internal(set) var migrationBackup: URL?

    public static let schemaVersion = 3

    public init(path: String) throws {
        db = try SQLiteDatabase(path: path)
        if path == ":memory:" {
            attachmentsDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("cortex-attachments-\(UUID().uuidString)", isDirectory: true)
        } else {
            attachmentsDirectory = URL(fileURLWithPath: path).deletingLastPathComponent()
                .appendingPathComponent("Attachments", isDirectory: true)
        }
        try migrate()
    }

    public static func inMemory() throws -> RecordStore { try RecordStore(path: ":memory:") }

    /// Changes whenever another connection (the web Composer's server, `cortex serve`, the CLI, an
    /// agent) commits to this database. Writes through this connection do not change it.
    public func externalChangeToken() -> Int? {
        (try? db.query("PRAGMA data_version"))?.first?.values.first?.int
    }

    /// `~/Library/Application Support/Cortex/cortex.sqlite`, overridable with `CORTEX_DB` in the
    /// environment or, for an app opened through a link (which gets no environment), in that app's
    /// own defaults domain: `defaults write <bundle id> CORTEX_DB <path>`.
    public static func defaultPath() throws -> String {
        if let env = ProcessInfo.processInfo.environment["CORTEX_DB"], !env.isEmpty { return env }
        if let pref = UserDefaults.standard.string(forKey: "CORTEX_DB"), !pref.isEmpty { return pref }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cortex", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cortex.sqlite").path
    }

    public var supportDirectory: URL { attachmentsDirectory.deletingLastPathComponent() }

    // MARK: Records

    /// Inserts or updates a record and returns it with its new version.
    ///
    /// - A record loaded from the store carries its `version`; if the stored copy has moved on
    ///   since, the save is refused with `StoreError.conflict` instead of overwriting the other change.
    /// - Before content changes, the previous state is kept as a revision (at most every
    ///   `revisionInterval` seconds while typing; always when `reason` is given).
    /// - Manuscripts: `Approved` / `Published` can only be set with `workflow: true`, and editing an
    ///   approved or published manuscript sends it back to Review / Revised.
    @discardableResult
    public func save(_ record: Record, touch: Bool = true, reason: String? = nil, workflow: Bool = false) throws -> Record {
        try save(record, touch: touch, reason: reason, workflow: workflow, snapshot: true)
    }

    @discardableResult
    func save(_ record: Record, touch: Bool, reason: String?, workflow: Bool, snapshot: Bool) throws -> Record {
        var r = record
        r.tags = Record.normalise(tags: r.tags)
        if touch { r.updatedAt = Date() }
        let saved: Record = try db.transaction {
            let existing = try self.record(r.id)
            if let existing {
                if r.version > 0, existing.version != r.version { throw StoreError.conflict(current: existing) }
                if r.kind == .manuscript || existing.kind == .manuscript { try applyWorkflow(&r, existing: existing, workflow: workflow) }
                if snapshot, existing.contentDiffers(from: r) {
                    let last = try lastRevisionDate(r.id)
                    if reason != nil || last.map({ Date().timeIntervalSince($0) >= revisionInterval }) ?? true {
                        try insertRevision(Revision(of: existing, reason: reason ?? "autosave", author: actor))
                    }
                }
            } else if r.kind == .manuscript, !workflow, !Workflow.manual.contains(r.status) {
                throw StoreError.workflow("A new manuscript cannot start as \(r.status).")
            }
            r.version = (existing?.version ?? 0) + 1
            let fieldsJSON = try Self.json(r.fields.filter { !$0.value.isEmpty })
            try db.execute("""
            INSERT INTO records (id, kind, title, body, status, priority, due_date, fields, pinned, created_at, updated_at,
                                 version, epistemic, origin, verified)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET kind=excluded.kind, title=excluded.title, body=excluded.body,
                status=excluded.status, priority=excluded.priority, due_date=excluded.due_date,
                fields=excluded.fields, pinned=excluded.pinned, updated_at=excluded.updated_at,
                version=excluded.version, epistemic=excluded.epistemic, origin=excluded.origin, verified=excluded.verified
            """, [
                .text(r.id), .text(r.kind.rawValue), .text(r.title), .text(r.body), .text(r.status),
                .int(Int64(r.priority)), r.dueDate.map { .double($0.timeIntervalSince1970) } ?? .null,
                .text(fieldsJSON), .int(r.pinned ? 1 : 0),
                .double(r.createdAt.timeIntervalSince1970), .double(r.updatedAt.timeIntervalSince1970),
                .int(Int64(r.version)), r.epistemic.map { .text($0.rawValue) } ?? .null,
                .text(r.origin), .int(r.verified ? 1 : 0),
            ])
            try setTags(r.tags, for: r.id)
            try reindex(r)
            return r
        }
        onChange?()
        return saved
    }

    private func applyWorkflow(_ r: inout Record, existing: Record, workflow: Bool) throws {
        guard !workflow else { return }
        let locked: Set<String> = [Workflow.approved, Workflow.published]
        if r.status != existing.status, locked.contains(r.status) {
            throw StoreError.workflow("“\(r.status)” can only be set by the \(r.status == Workflow.approved ? "approval" : "publishing") workflow.")
        }
        var unchangedStatus = r
        unchangedStatus.status = existing.status
        if locked.contains(existing.status), r.status == existing.status, existing.contentDiffers(from: unchangedStatus) {
            // Editing approved text invalidates the approval.
            r.status = existing.status == Workflow.published ? Workflow.revised : Workflow.review
        }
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

    /// Rebuilds the search entry for a record, including text extracted from its attachments.
    func reindex(_ r: Record) throws {
        try db.execute("DELETE FROM records_fts WHERE record_id = ?", [.text(r.id)])
        let attachmentText = try db.query("SELECT extracted_text AS t FROM attachments WHERE record_id = ?", [.text(r.id)])
            .compactMap { $0["t"]?.string }
        let extra = ([r.kind.title, r.status, r.epistemic?.title ?? ""] + r.fields.values + r.tags + attachmentText)
            .joined(separator: " ")
        try db.execute("INSERT INTO records_fts (record_id, title, body, extra) VALUES (?,?,?,?)",
                       [.text(r.id), .text(r.title), .text(r.body), .text(extra)])
    }

    /// Deletes a record. Its last state and links are kept in history, so it can be restored.
    public func delete(_ id: RecordID) throws {
        try db.transaction {
            guard let existing = try record(id) else { return }
            let links = try db.query("SELECT * FROM links WHERE from_id = ? OR to_id = ?", [.text(id), .text(id)])
                .compactMap(Self.decodeLink)
            try insertRevision(Revision(of: existing, reason: "deleted", author: actor), links: links)
            for a in try attachments(of: id) {
                try? FileManager.default.removeItem(at: fileURL(for: a).deletingLastPathComponent())
            }
            try db.execute("DELETE FROM records WHERE id = ?", [.text(id)])
            try db.execute("DELETE FROM records_fts WHERE record_id = ?", [.text(id)])
            try db.execute("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM record_tags)")
        }
        onChange?()
    }

    public func record(_ id: RecordID) throws -> Record? {
        try fetch("SELECT * FROM records WHERE id = ?", [.text(id)]).first
    }

    /// A full id, or an unambiguous prefix of one (as printed by the CLI).
    public func resolve(_ idOrPrefix: String) throws -> Record {
        if let r = try record(idOrPrefix) { return r }
        let matches = try fetch("SELECT * FROM records WHERE id LIKE ? LIMIT 3", [.text(idOrPrefix.lowercased() + "%")])
        guard matches.count == 1 else {
            throw StoreError.notFound(matches.isEmpty ? "No record \(idOrPrefix)" : "Ambiguous id \(idOrPrefix)")
        }
        return matches[0]
    }

    public struct Filter: Sendable {
        public var kinds: [RecordKind]?
        public var tag: String?
        public var includeDone: Bool
        public var limit: Int?
        public var sourceTypes: [SourceType]?
        public var unverifiedOnly: Bool

        public init(kinds: [RecordKind]? = nil, tag: String? = nil, includeDone: Bool = true, limit: Int? = nil,
                    sourceTypes: [SourceType]? = nil, unverifiedOnly: Bool = false) {
            self.kinds = kinds
            self.tag = tag
            self.includeDone = includeDone
            self.limit = limit
            self.sourceTypes = sourceTypes
            self.unverifiedOnly = unverifiedOnly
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
        if filter.unverifiedOnly { clauses.append("r.verified = 0") }
        if !clauses.isEmpty { sql += " WHERE " + clauses.joined(separator: " AND ") }
        sql += " ORDER BY r.pinned DESC, r.updated_at DESC"
        var result = try fetch(sql, params)
        if let types = filter.sourceTypes { result.removeAll { $0.sourceType.map { !types.contains($0) } ?? true } }
        if !filter.includeDone { result.removeAll(where: \.isDone) }
        if let limit = filter.limit { result = Array(result.prefix(limit)) }
        return result
    }

    public func records(kind: RecordKind) throws -> [Record] { try records(Filter(kinds: [kind])) }

    public func count(kind: RecordKind) throws -> Int {
        try db.query("SELECT COUNT(*) AS n FROM records WHERE kind = ?", [.text(kind.rawValue)]).first?["n"]?.int ?? 0
    }

    public func count(where clause: String, _ params: [SQLValue] = []) throws -> Int {
        try db.query("SELECT COUNT(*) AS n FROM records WHERE \(clause)", params).first?["n"]?.int ?? 0
    }

    /// Sources by citation key (case-insensitive).
    public func source(citekey: String) throws -> Record? {
        try fetch("SELECT * FROM records WHERE kind = 'source' AND lower(json_extract(fields, '$.citekey')) = lower(?)",
                  [.text(citekey)]).first
    }

    // MARK: Search

    /// Full-text search with prefix matching. Supports `#tag` and `kind:<kind>` filters,
    /// e.g. `coase #firm kind:theory`.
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

    /// Relates two records. Returns nil if they are the same record or already related this way.
    @discardableResult
    public func link(_ fromID: RecordID, to toID: RecordID, as relation: Relation = .related,
                     strength: EvidenceStrength? = nil, locator: String = "", note: String = "",
                     origin: String? = nil) throws -> Link? {
        guard fromID != toID else { return nil }
        let link = Link(fromID: fromID, toID: toID, relation: relation, strength: strength,
                        locator: locator, note: note, origin: origin ?? actor)
        try db.execute("""
        INSERT OR IGNORE INTO links (id, from_id, to_id, relation, created_at, strength, locator, note, origin)
        VALUES (?,?,?,?,?,?,?,?,?)
        """, [.text(link.id), .text(fromID), .text(toID), .text(relation.rawValue),
              .double(link.createdAt.timeIntervalSince1970), strength.map { .text($0.rawValue) } ?? .null,
              .text(locator), .text(note), .text(link.origin)])
        guard db.changes > 0 else { return nil }
        onChange?()
        return link
    }

    /// Updates evidence attributes (strength, locator, note) or the relation of a link.
    public func update(_ link: Link) throws {
        try db.execute("UPDATE links SET relation = ?, strength = ?, locator = ?, note = ? WHERE id = ?", [
            .text(link.relation.rawValue), link.strength.map { .text($0.rawValue) } ?? .null,
            .text(link.locator), .text(link.note), .text(link.id),
        ])
        onChange?()
    }

    public func unlink(_ linkID: String) throws {
        try db.execute("DELETE FROM links WHERE id = ?", [.text(linkID)])
        onChange?()
    }

    public func links() throws -> [Link] {
        try db.query("SELECT * FROM links").compactMap(Self.decodeLink)
    }

    public func link(id: String) throws -> Link? {
        try db.query("SELECT * FROM links WHERE id = ?", [.text(id)]).compactMap(Self.decodeLink).first
    }

    /// Every record linked to `id`, in either direction.
    public func connections(of id: RecordID) throws -> [Connection] {
        let rows = try db.query("SELECT * FROM links WHERE from_id = ? OR to_id = ? ORDER BY created_at", [.text(id), .text(id)])
        let links = rows.compactMap(Self.decodeLink)
        let otherIDs = Array(Set(links.map { $0.fromID == id ? $0.toID : $0.fromID }))
        guard !otherIDs.isEmpty else { return [] }
        let others = Dictionary(uniqueKeysWithValues: try records(ids: otherIDs).map { ($0.id, $0) })
        return links.compactMap { link in
            let outgoing = link.fromID == id
            guard let other = others[outgoing ? link.toID : link.fromID] else { return nil }
            return Connection(link: link, other: other, outgoing: outgoing)
        }
    }

    public func records(ids: [RecordID]) throws -> [Record] {
        guard !ids.isEmpty else { return [] }
        var result: [Record] = []
        for chunk in stride(from: 0, to: ids.count, by: 500).map({ Array(ids[$0..<min($0 + 500, ids.count)]) }) {
            result += try fetch("SELECT * FROM records WHERE id IN (\(chunk.map { _ in "?" }.joined(separator: ",")))",
                                chunk.map { .text($0) })
        }
        return result
    }

    /// Records that are not yet connected to anything: candidates for triage.
    public func unconnected(limit: Int = 50) throws -> [Record] {
        try fetch("""
        SELECT * FROM records WHERE id NOT IN (SELECT from_id FROM links UNION SELECT to_id FROM links)
        ORDER BY updated_at DESC LIMIT ?
        """, [.int(Int64(limit))])
    }

    // MARK: Settings

    public func setting(_ key: String) throws -> String? {
        try db.query("SELECT value FROM settings WHERE key = ?", [.text(key)]).first?["value"]?.string
    }

    public func setSetting(_ key: String, _ value: String?) throws {
        if let value {
            try db.execute("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           [.text(key), .text(value)])
        } else {
            try db.execute("DELETE FROM settings WHERE key = ?", [.text(key)])
        }
    }

    // MARK: Decoding

    func fetch(_ sql: String, _ params: [SQLValue] = []) throws -> [Record] {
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

    static func decodeFields(_ value: SQLValue?) -> [String: String] {
        (value?.string?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    static func decodeRecord(_ row: SQLRow) -> Record? {
        guard let id = row["id"]?.string, let kindRaw = row["kind"]?.string,
              let kind = RecordKind(rawValue: kindRaw) else { return nil }
        let epistemic: Epistemic? = row["epistemic"]?.string.flatMap(Epistemic.init(rawValue:))
        return Record(
            id: id, kind: kind,
            title: row["title"]?.string ?? "",
            body: row["body"]?.string ?? "",
            status: row["status"]?.string,
            priority: row["priority"]?.int ?? 0,
            dueDate: row["due_date"]?.double.map { Date(timeIntervalSince1970: $0) },
            fields: decodeFields(row["fields"]),
            pinned: (row["pinned"]?.int ?? 0) != 0,
            createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0),
            updatedAt: Date(timeIntervalSince1970: row["updated_at"]?.double ?? 0),
            version: row["version"]?.int ?? 1,
            epistemic: .some(epistemic),
            origin: row["origin"]?.string ?? "user",
            verified: (row["verified"]?.int ?? 1) != 0
        )
    }

    static func decodeLink(_ row: SQLRow) -> Link? {
        guard let id = row["id"]?.string, let from = row["from_id"]?.string, let to = row["to_id"]?.string else { return nil }
        return Link(id: id, fromID: from, toID: to,
                    relation: Relation(rawValue: row["relation"]?.string ?? "") ?? .related,
                    createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0),
                    strength: row["strength"]?.string.flatMap(EvidenceStrength.init(rawValue:)),
                    locator: row["locator"]?.string ?? "",
                    note: row["note"]?.string ?? "",
                    origin: row["origin"]?.string ?? "user")
    }

    static func json<T: Encodable>(_ value: T) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        enc.dateEncodingStrategy = .secondsSince1970
        return String(data: try enc.encode(value), encoding: .utf8) ?? "{}"
    }

    static func decode<T: Decodable>(_ type: T.Type, _ value: SQLValue?) -> T? {
        guard let data = value?.string?.data(using: .utf8) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(type, from: data)
    }
}
