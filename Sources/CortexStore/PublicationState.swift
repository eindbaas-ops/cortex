import CortexDomain
import Foundation

/// Publication bookkeeping for a manuscript. Kept apart from the manuscript itself so the
/// approved text is pinned to a revision and cannot drift while you keep editing.
public struct PublicationState: Codable, Hashable, Sendable {
    public var recordID: RecordID
    /// The revision (snapshot) that was approved; publishing always sends this, never the live draft.
    public var approvedRevisionID: String?
    public var approvedAt: Date?
    /// Number of times a new approved revision has been published (1 for the first publication).
    public var revisionNumber: Int
    public var publishedRevisionID: String?
    public var publishedAt: Date?
    /// When revision 1 went out; never changes afterwards.
    public var firstPublishedAt: Date?
    public var publicURL: String?

    public init(recordID: RecordID) {
        self.recordID = recordID
        revisionNumber = 0
    }
}

public struct PublicationEvent: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var recordID: RecordID
    public var revisionNumber: Int
    /// `approved`, `dry-run`, `published`, `failed`, `skipped`.
    public var action: String
    public var mode: String
    public var idempotencyKey: String
    public var payloadSHA256: String
    public var httpStatus: Int?
    public var message: String
    public var createdAt: Date

    public init(id: String = UUID().uuidString.lowercased(), recordID: RecordID, revisionNumber: Int, action: String,
                mode: String, idempotencyKey: String, payloadSHA256: String, httpStatus: Int? = nil,
                message: String = "", createdAt: Date = Date()) {
        self.id = id
        self.recordID = recordID
        self.revisionNumber = revisionNumber
        self.action = action
        self.mode = mode
        self.idempotencyKey = idempotencyKey
        self.payloadSHA256 = payloadSHA256
        self.httpStatus = httpStatus
        self.message = message
        self.createdAt = createdAt
    }
}

extension RecordStore {
    public func publicationState(_ id: RecordID) throws -> PublicationState {
        guard let row = try db.query("SELECT * FROM publications WHERE record_id = ?", [.text(id)]).first else {
            return PublicationState(recordID: id)
        }
        var s = PublicationState(recordID: id)
        s.approvedRevisionID = row["approved_revision"]?.string
        s.approvedAt = row["approved_at"]?.double.map { Date(timeIntervalSince1970: $0) }
        s.revisionNumber = row["revision_number"]?.int ?? 0
        s.publishedRevisionID = row["published_revision"]?.string
        s.publishedAt = row["published_at"]?.double.map { Date(timeIntervalSince1970: $0) }
        s.publicURL = row["public_url"]?.string
        s.firstPublishedAt = row["first_published_at"]?.double.map { Date(timeIntervalSince1970: $0) }
        return s
    }

    public func setPublicationState(_ s: PublicationState) throws {
        try db.execute("""
        INSERT INTO publications (record_id, approved_revision, approved_at, revision_number, published_revision, published_at, public_url, first_published_at)
        VALUES (?,?,?,?,?,?,?,?)
        ON CONFLICT(record_id) DO UPDATE SET approved_revision = excluded.approved_revision, approved_at = excluded.approved_at,
            revision_number = excluded.revision_number, published_revision = excluded.published_revision,
            published_at = excluded.published_at, public_url = excluded.public_url,
            first_published_at = excluded.first_published_at
        """, [.text(s.recordID), s.approvedRevisionID.map { .text($0) } ?? .null,
              s.approvedAt.map { .double($0.timeIntervalSince1970) } ?? .null, .int(Int64(s.revisionNumber)),
              s.publishedRevisionID.map { .text($0) } ?? .null,
              s.publishedAt.map { .double($0.timeIntervalSince1970) } ?? .null, s.publicURL.map { .text($0) } ?? .null,
              s.firstPublishedAt.map { .double($0.timeIntervalSince1970) } ?? .null])
        onChange?()
    }

    /// Pins the manuscript's current text as the approved revision and sets status to Approved.
    /// Call through `PublicationService.approve`, which checks the manuscript first.
    @discardableResult
    public func markApproved(_ id: RecordID) throws -> Revision {
        try db.transaction {
            guard var m = try record(id), m.kind == .manuscript else { throw StoreError.notFound("No manuscript \(id)") }
            m.status = Workflow.approved
            m = try save(m, touch: false, reason: nil, workflow: true, snapshot: false)
            let rev = Revision(of: m, reason: "approved", author: actor)
            try insertRevision(rev)
            var s = try publicationState(id)
            s.approvedRevisionID = rev.id
            s.approvedAt = rev.createdAt
            try setPublicationState(s)
            return rev
        }
    }

    /// Records a successful publication of the approved revision.
    public func markPublished(_ id: RecordID, revisionNumber: Int, publicURL: String?) throws {
        try db.transaction {
            guard var m = try record(id) else { throw StoreError.notFound("No manuscript \(id)") }
            var s = try publicationState(id)
            s.revisionNumber = revisionNumber
            s.publishedRevisionID = s.approvedRevisionID
            s.publishedAt = Date()
            if s.firstPublishedAt == nil { s.firstPublishedAt = s.publishedAt }
            if let publicURL, !publicURL.isEmpty { s.publicURL = publicURL }
            try setPublicationState(s)
            m.status = Workflow.published
            try save(m, touch: false, reason: nil, workflow: true, snapshot: false)
        }
    }

    public func addPublicationEvent(_ e: PublicationEvent) throws {
        try db.execute("""
        INSERT INTO publication_events (id, record_id, revision_number, action, mode, idempotency_key, payload_sha256,
                                        http_status, message, created_at)
        VALUES (?,?,?,?,?,?,?,?,?,?)
        """, [.text(e.id), .text(e.recordID), .int(Int64(e.revisionNumber)), .text(e.action), .text(e.mode),
              .text(e.idempotencyKey), .text(e.payloadSHA256), e.httpStatus.map { .int(Int64($0)) } ?? .null,
              .text(e.message), .double(e.createdAt.timeIntervalSince1970)])
        onChange?()
    }

    public func publicationEvents(of id: RecordID) throws -> [PublicationEvent] {
        try db.query("SELECT * FROM publication_events WHERE record_id = ? ORDER BY created_at DESC", [.text(id)]).map { row in
            PublicationEvent(id: row["id"]?.string ?? "", recordID: id, revisionNumber: row["revision_number"]?.int ?? 0,
                             action: row["action"]?.string ?? "", mode: row["mode"]?.string ?? "",
                             idempotencyKey: row["idempotency_key"]?.string ?? "",
                             payloadSHA256: row["payload_sha256"]?.string ?? "", httpStatus: row["http_status"]?.int,
                             message: row["message"]?.string ?? "",
                             createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0))
        }
    }

    /// The successful publication made with this idempotency key, if any.
    public func publishedEvent(idempotencyKey: String) throws -> PublicationEvent? {
        try db.query("SELECT record_id FROM publication_events WHERE idempotency_key = ? AND action = 'published' LIMIT 1",
                     [.text(idempotencyKey)]).first?["record_id"]?.string
            .flatMap { try publicationEvents(of: $0).first { $0.idempotencyKey == idempotencyKey && $0.action == "published" } }
    }
}
