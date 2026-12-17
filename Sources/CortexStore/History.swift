import CortexDomain
import Foundation

/// Revision history: every record keeps earlier states, deletions can be undone and
/// manuscripts get named checkpoints, approvals and side-by-side comparison.
extension RecordStore {
    func insertRevision(_ rev: Revision, links: [Link]? = nil) throws {
        try db.execute("""
        INSERT INTO revisions (id, record_id, version, kind, title, body, status, fields, reason, label, author,
                               word_count, links, created_at)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """, [
            .text(rev.id), .text(rev.recordID), .int(Int64(rev.version)), .text(rev.kind.rawValue), .text(rev.title),
            .text(rev.body), .text(rev.status), .text(try Self.json(rev.fields)), .text(rev.reason), .text(rev.label),
            .text(rev.author), .int(Int64(rev.wordCount)), try links.map { .text(try Self.json($0)) } ?? .null,
            .double(rev.createdAt.timeIntervalSince1970),
        ])
    }

    func lastRevisionDate(_ id: RecordID) throws -> Date? {
        try db.query("SELECT MAX(created_at) AS t FROM revisions WHERE record_id = ?", [.text(id)])
            .first?["t"]?.double.map { Date(timeIntervalSince1970: $0) }
    }

    /// Newest first.
    public func revisions(of id: RecordID) throws -> [Revision] {
        try db.query("SELECT * FROM revisions WHERE record_id = ? ORDER BY created_at DESC", [.text(id)])
            .compactMap(Self.decodeRevision)
    }

    public func revision(_ id: String) throws -> Revision? {
        try db.query("SELECT * FROM revisions WHERE id = ?", [.text(id)]).compactMap(Self.decodeRevision).first
    }

    /// Saves the current state as a named version ("checkpoint"), independent of autosave timing.
    @discardableResult
    public func checkpoint(_ id: RecordID, label: String = "", reason: String = "checkpoint") throws -> Revision {
        guard let r = try record(id) else { throw StoreError.notFound("No record \(id)") }
        let rev = Revision(of: r, reason: reason, label: label, author: actor)
        try insertRevision(rev)
        onChange?()
        return rev
    }

    /// Puts an earlier state back. The state being replaced is kept first, so a restore can itself be undone.
    /// A deleted record is recreated with the links whose other end still exists.
    @discardableResult
    public func restore(_ revisionID: String) throws -> Record {
        guard let rev = try revision(revisionID) else { throw StoreError.notFound("No revision \(revisionID)") }
        return try db.transaction {
            if var current = try record(rev.recordID) {
                try insertRevision(Revision(of: current, reason: "before-restore", author: actor))
                current.title = rev.title
                current.body = rev.body
                current.fields = rev.fields
                current.change(kind: rev.kind)
                if current.kind != .manuscript { current.status = rev.status }
                return try save(current, touch: true, reason: nil, workflow: false, snapshot: false)
            }
            let status = rev.kind == .manuscript && !Workflow.manual.contains(rev.status) ? Workflow.review : rev.status
            let restored = try save(Record(id: rev.recordID, kind: rev.kind, title: rev.title, body: rev.body,
                                           status: status, fields: rev.fields),
                                    touch: true, reason: nil, workflow: false, snapshot: false)
            let row = try db.query("SELECT links FROM revisions WHERE id = ?", [.text(revisionID)]).first
            for l in Self.decode([Link].self, row?["links"]) ?? [] where try record(l.fromID) != nil && record(l.toID) != nil {
                try link(l.fromID, to: l.toID, as: l.relation, strength: l.strength, locator: l.locator, note: l.note, origin: l.origin)
            }
            return restored
        }
    }

    /// Records that were deleted and not restored, newest first (their last state).
    public func deletedRecords(limit: Int = 200) throws -> [Revision] {
        try db.query("""
        SELECT * FROM revisions WHERE reason = 'deleted' AND record_id NOT IN (SELECT id FROM records)
        ORDER BY created_at DESC LIMIT ?
        """, [.int(Int64(limit))]).compactMap(Self.decodeRevision)
    }

    static func decodeRevision(_ row: SQLRow) -> Revision? {
        guard let id = row["id"]?.string, let rid = row["record_id"]?.string,
              let kind = RecordKind(rawValue: row["kind"]?.string ?? "") else { return nil }
        return Revision(id: id, recordID: rid, version: row["version"]?.int ?? 0, kind: kind,
                        title: row["title"]?.string ?? "", body: row["body"]?.string ?? "",
                        status: row["status"]?.string ?? "", fields: decodeFields(row["fields"]),
                        reason: row["reason"]?.string ?? "", label: row["label"]?.string ?? "",
                        author: row["author"]?.string ?? "", wordCount: row["word_count"]?.int ?? 0,
                        createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0))
    }
}
