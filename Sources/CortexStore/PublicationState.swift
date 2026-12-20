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
    /// A revision sent to n8n whose storage by Convergency is not yet confirmed.
    public var pendingKey: String?
    public var pendingSHA256: String?
    public var pendingRevision: Int?
    public var pendingSince: Date?
    public var isAwaitingConfirmation: Bool { pendingKey != nil }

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
        s.pendingKey = row["pending_key"]?.string
        s.pendingSHA256 = row["pending_sha"]?.string
        s.pendingRevision = row["pending_revision"]?.int
        s.pendingSince = row["pending_since"]?.double.map { Date(timeIntervalSince1970: $0) }
        return s
    }

    public func setPublicationState(_ s: PublicationState) throws {
        try db.execute("""
        INSERT INTO publications (record_id, approved_revision, approved_at, revision_number, published_revision, published_at,
                                  public_url, first_published_at, pending_key, pending_sha, pending_revision, pending_since)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(record_id) DO UPDATE SET approved_revision = excluded.approved_revision, approved_at = excluded.approved_at,
            revision_number = excluded.revision_number, published_revision = excluded.published_revision,
            published_at = excluded.published_at, public_url = excluded.public_url,
            first_published_at = excluded.first_published_at, pending_key = excluded.pending_key,
            pending_sha = excluded.pending_sha, pending_revision = excluded.pending_revision,
            pending_since = excluded.pending_since
        """, [.text(s.recordID), s.approvedRevisionID.map { .text($0) } ?? .null,
              s.approvedAt.map { .double($0.timeIntervalSince1970) } ?? .null, .int(Int64(s.revisionNumber)),
              s.publishedRevisionID.map { .text($0) } ?? .null,
              s.publishedAt.map { .double($0.timeIntervalSince1970) } ?? .null, s.publicURL.map { .text($0) } ?? .null,
              s.firstPublishedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
              s.pendingKey.map { .text($0) } ?? .null, s.pendingSHA256.map { .text($0) } ?? .null,
              s.pendingRevision.map { .int(Int64($0)) } ?? .null,
              s.pendingSince.map { .double($0.timeIntervalSince1970) } ?? .null])
        onChange?()
    }

    /// Records that n8n accepted a revision but Convergency has not yet confirmed storing it.
    /// The manuscript stays Approved: it is not Published until a receipt confirms persistence.
    public func markAwaitingConfirmation(_ id: RecordID, revisionNumber: Int, idempotencyKey: String, sha256: String) throws {
        var s = try publicationState(id)
        s.pendingKey = idempotencyKey
        s.pendingSHA256 = sha256
        s.pendingRevision = revisionNumber
        s.pendingSince = s.pendingSince ?? Date()
        try setPublicationState(s)
    }

    /// Manuscripts sent to n8n and still waiting for Convergency's confirmation.
    public func awaitingConfirmation() throws -> [PublicationState] {
        try db.query("SELECT record_id FROM publications WHERE pending_key IS NOT NULL ORDER BY pending_since")
            .compactMap { $0["record_id"]?.string }.map { try publicationState($0) }
    }

    // MARK: Receipts

    public func addReceipt(_ r: PublicationReceipt) throws {
        try db.execute("""
        INSERT INTO publication_receipts (receipt_id, record_id, article_id, revision, payload_sha256, status, url,
                                          received_at, persisted, via, confirmed_at)
        VALUES (?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(receipt_id) DO UPDATE SET persisted = excluded.persisted, url = excluded.url,
            status = excluded.status, via = excluded.via, confirmed_at = excluded.confirmed_at
        """, [.text(r.receiptID), .text(r.recordID), .text(r.articleID), .int(Int64(r.revision)), .text(r.payloadSHA256),
              .text(r.status), .text(r.url), .text(r.receivedAt), .int(r.persisted ? 1 : 0), .text(r.via),
              .double(r.confirmedAt.timeIntervalSince1970)])
        onChange?()
    }

    public func receipts(of id: RecordID) throws -> [PublicationReceipt] {
        try db.query("SELECT * FROM publication_receipts WHERE record_id = ? OR article_id = ? ORDER BY revision DESC, confirmed_at DESC",
                     [.text(id), .text(id)]).map { row in
            PublicationReceipt(receiptID: row["receipt_id"]?.string ?? "", recordID: row["record_id"]?.string ?? "",
                               articleID: row["article_id"]?.string ?? "", revision: row["revision"]?.int ?? 0,
                               payloadSHA256: row["payload_sha256"]?.string ?? "", status: row["status"]?.string ?? "",
                               url: row["url"]?.string ?? "", receivedAt: row["received_at"]?.string ?? "",
                               persisted: (row["persisted"]?.int ?? 0) == 1, via: row["via"]?.string ?? "",
                               confirmedAt: Date(timeIntervalSince1970: row["confirmed_at"]?.double ?? 0))
        }
    }

    // MARK: Publication records

    /// The `publication` record that mirrors a public article, found by its stable article id.
    public func publicationRecord(articleID: String) throws -> Record? {
        try records(kind: .publication).first { $0.fields["articleID"] == articleID }
    }

    /// Creates or updates the publication record for a public article and links it to its manuscript
    /// (`publication derives from manuscript`). Matching is by article id, so importing twice or
    /// confirming a new revision never creates a duplicate.
    @discardableResult
    public func upsertPublication(_ p: PublicArticle, manuscriptID: RecordID? = nil, origin: String? = nil) throws -> (record: Record, created: Bool) {
        try db.transaction {
            let existing = try publicationRecord(articleID: p.articleID)
            var r = existing ?? Record(kind: .publication, title: p.title, origin: origin ?? actor, verified: true)
            var fields = r.fields
            fields["articleID"] = p.articleID
            if !p.slug.isEmpty { fields["slug"] = p.slug }
            if !p.url.isEmpty { fields["url"] = p.url }
            if p.revision > 0 { fields["revision"] = String(p.revision) }
            if !p.publishedAt.isEmpty { fields["publishedAt"] = p.publishedAt }
            if let rid = p.receiptID { fields["receiptID"] = rid }
            fields["platform"] = fields["platform"] ?? "Convergency"
            fields["demonstration"] = p.demonstration ? "yes" : (fields["demonstration"] ?? "no")
            let status = p.confirmed ? Publications.live : (existing?.status ?? Publications.awaiting)
            var tags = r.tags
            if p.demonstration, !tags.contains("demonstration") { tags.append("demonstration") }
            let changed = existing == nil || fields != r.fields || status != r.status || tags != r.tags
                || (!p.title.isEmpty && p.title != r.title) || (!p.abstract.isEmpty && p.abstract != r.body)
            if changed {
                r.fields = fields
                r.status = status
                r.tags = tags
                if !p.title.isEmpty { r.title = p.title }
                if !p.abstract.isEmpty { r.body = p.abstract }
                r = try save(r, reason: existing == nil ? nil : "publication sync")
            }
            let manuscript = try manuscriptID ?? record(p.articleID).flatMap { $0.kind == .manuscript ? $0.id : nil }
            if let manuscript { try link(r.id, to: manuscript, as: .derivesFrom) }
            return (r, existing == nil)
        }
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
            s.pendingKey = nil
            s.pendingSHA256 = nil
            s.pendingRevision = nil
            s.pendingSince = nil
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

/// Convergency's proof that it stored a revision. `persisted` is true only when the status
/// endpoint confirmed that the content store holds this revision with this payload hash.
public struct PublicationReceipt: Codable, Hashable, Sendable, Identifiable {
    public var receiptID: String
    public var recordID: RecordID
    public var articleID: String
    public var revision: Int
    public var payloadSHA256: String
    /// `published` or `duplicate`, as Convergency reported it.
    public var status: String
    public var url: String
    public var receivedAt: String
    public var persisted: Bool
    /// How CORTEX learned of it: `n8n response`, `status endpoint`, or `import`.
    public var via: String
    public var confirmedAt: Date
    public var id: String { receiptID }

    public init(receiptID: String, recordID: RecordID, articleID: String, revision: Int, payloadSHA256: String,
                status: String, url: String, receivedAt: String, persisted: Bool, via: String, confirmedAt: Date = Date()) {
        self.receiptID = receiptID
        self.recordID = recordID
        self.articleID = articleID
        self.revision = revision
        self.payloadSHA256 = payloadSHA256
        self.status = status
        self.url = url
        self.receivedAt = receivedAt
        self.persisted = persisted
        self.via = via
        self.confirmedAt = confirmedAt
    }
}

/// An article as the public site knows it.
public struct PublicArticle: Hashable, Sendable {
    public var articleID: String
    public var title: String
    public var slug: String
    public var url: String
    public var abstract: String
    public var revision: Int
    public var publishedAt: String
    public var demonstration: Bool
    public var receiptID: String?
    /// True when Convergency confirmed it holds this revision.
    public var confirmed: Bool

    public init(articleID: String, title: String = "", slug: String = "", url: String = "", abstract: String = "",
                revision: Int = 0, publishedAt: String = "", demonstration: Bool = false, receiptID: String? = nil,
                confirmed: Bool = true) {
        self.articleID = articleID
        self.title = title
        self.slug = slug
        self.url = url
        self.abstract = abstract
        self.revision = revision
        self.publishedAt = publishedAt
        self.demonstration = demonstration
        self.receiptID = receiptID
        self.confirmed = confirmed
    }
}
