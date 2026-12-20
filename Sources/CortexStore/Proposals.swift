import CortexDomain
import Foundation

/// Agent-proposed changes. Agents write proposals; only a person applies them (in the app).
/// Accepted records are marked `origin = agent:<name>` and `verified = false` until confirmed.
extension RecordStore {
    @discardableResult
    public func propose(_ proposal: Proposal) throws -> Proposal {
        try validate(proposal)
        try db.execute("""
        INSERT INTO proposals (id, agent, action, target_id, payload, rationale, status, created_at, result, request_id)
        VALUES (?,?,?,?,?,?,?,?,?,?)
        """, [.text(proposal.id), .text(proposal.agent), .text(proposal.action.rawValue),
              proposal.targetID.map { .text($0) } ?? .null, .text(try Self.json(proposal.payload)),
              .text(proposal.rationale), .text(Proposal.Status.pending.rawValue),
              .double(proposal.createdAt.timeIntervalSince1970), .text(""),
              proposal.requestID.map { .text($0) } ?? .null])
        onChange?()
        return proposal
    }

    private func validate(_ p: Proposal) throws {
        let agent = p.agent.trimmingCharacters(in: .whitespaces)
        guard !agent.isEmpty else { throw StoreError.invalid("A proposal needs an agent name.") }
        func exists(_ id: RecordID?, _ what: String) throws {
            guard let id, try record(id) != nil else { throw StoreError.invalid("\(what) \(id ?? "(missing)") does not exist.") }
        }
        switch p.action {
        case .createRecord:
            guard let title = p.payload.title, !title.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw StoreError.invalid("create_record needs a title.")
            }
            if let k = p.payload.kind, RecordKind(loose: k) == nil { throw StoreError.invalid("Unknown kind \(k).") }
            if k(p.payload.kind) == .manuscript { throw StoreError.invalid("Use create_manuscript to propose a manuscript draft.") }
            for l in p.payload.links ?? [] { try exists(l.to, "Link target") }
        case .updateRecord:
            try exists(p.targetID, "Target")
            if try record(p.targetID!)?.kind == .manuscript {
                throw StoreError.invalid("Use revise_manuscript for manuscripts.")
            }
        case .link, .addEvidence:
            try exists(p.payload.from, "From record")
            try exists(p.payload.to, "To record")
            if let r = p.payload.relation, Relation(rawValue: r) == nil { throw StoreError.invalid("Unknown relation \(r).") }
            if p.action == .addEvidence, let r = p.payload.relation, !(Relation(rawValue: r)?.isEvidence ?? false) {
                throw StoreError.invalid("Evidence must use supports or contradicts.")
            }
        case .reviseManuscript:
            try exists(p.targetID, "Manuscript")
            guard try record(p.targetID!)?.kind == .manuscript else { throw StoreError.invalid("Target is not a manuscript.") }
            guard p.payload.body != nil || p.payload.title != nil else { throw StoreError.invalid("A revision needs a body or title.") }
        case .createManuscript:
            guard let title = p.payload.title, !title.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw StoreError.invalid("create_manuscript needs a title.")
            }
            if let kind = p.payload.kind, k(kind) != .manuscript { throw StoreError.invalid("create_manuscript always makes a manuscript; leave out kind.") }
            for l in p.payload.links ?? [] { try exists(l.to, "Link target") }
        }
    }

    private func k(_ s: String?) -> RecordKind? { s.flatMap(RecordKind.init(loose:)) }

    public func proposals(status: Proposal.Status? = .pending) throws -> [Proposal] {
        let rows = try status.map {
            try db.query("SELECT * FROM proposals WHERE status = ? ORDER BY created_at DESC", [.text($0.rawValue)])
        } ?? db.query("SELECT * FROM proposals ORDER BY created_at DESC")
        return rows.compactMap(Self.decodeProposal)
    }

    public func proposal(_ id: String) throws -> Proposal? {
        try db.query("SELECT * FROM proposals WHERE id = ?", [.text(id)]).compactMap(Self.decodeProposal).first
    }

    /// Applies a pending proposal. Returns the id of the record or link it produced.
    @discardableResult
    public func accept(_ id: String) throws -> String {
        guard let p = try proposal(id) else { throw StoreError.notFound("No proposal \(id)") }
        guard p.status == .pending else { throw StoreError.invalid("Proposal already \(p.status.rawValue).") }
        try validate(p)
        let origin = "agent:\(p.agent)"
        let previousActor = actor
        actor = origin
        defer { actor = previousActor }
        let result: String = try db.transaction {
            let payload = p.payload
            var produced = ""
            switch p.action {
            case .createRecord:
                let kind = k(payload.kind) ?? .note
                let epistemic = payload.epistemic.flatMap(Epistemic.init(rawValue:)) ?? kind.defaultEpistemic
                let r = try save(Record(kind: kind, title: payload.title ?? "Untitled", body: payload.body ?? "",
                                        fields: payload.fields ?? [:], tags: payload.tags ?? [],
                                        epistemic: .some(epistemic), origin: origin, verified: false))
                for l in payload.links ?? [] {
                    try link(r.id, to: l.to, as: Relation(rawValue: l.relation) ?? .related, origin: origin)
                }
                produced = r.id
            case .updateRecord:
                var r = try record(p.targetID!)!
                if let t = payload.title { r.title = t }
                if let b = payload.body { r.body = b }
                if let f = payload.fields { r.fields.merge(f) { $1 } }
                if let tags = payload.tags { r.tags = Record.normalise(tags: r.tags + tags) }
                if let e = payload.epistemic.flatMap(Epistemic.init(rawValue:)) { r.epistemic = e }
                r.verified = false
                produced = try save(r, reason: "agent").id
            case .link, .addEvidence:
                let relation = Relation(rawValue: payload.relation ?? "") ?? (p.action == .addEvidence ? .supports : .related)
                let l = try link(payload.from!, to: payload.to!, as: relation,
                                 strength: payload.strength.flatMap(EvidenceStrength.init(rawValue:)),
                                 locator: payload.locator ?? "", note: payload.note ?? "", origin: origin)
                produced = l?.id ?? "(already linked)"
            case .reviseManuscript:
                var m = try record(p.targetID!)!
                if let t = payload.title { m.title = t }
                if let b = payload.body { m.body = b }
                produced = try save(m, reason: "agent").id
            case .createManuscript:
                // Always a Draft: review, approval and publishing stay with a person in the app.
                let r = try save(Record(kind: .manuscript, title: payload.title ?? "Untitled", body: payload.body ?? "",
                                        status: Workflow.draft, fields: payload.fields ?? [:], tags: payload.tags ?? [],
                                        origin: origin, verified: false))
                for l in payload.links ?? [] {
                    try link(r.id, to: l.to, as: Relation(rawValue: l.relation) ?? .partOf, origin: origin)
                }
                produced = r.id
            }
            try db.execute("UPDATE proposals SET status = 'accepted', decided_at = ?, result = ? WHERE id = ?",
                           [.double(Date().timeIntervalSince1970), .text(produced), .text(id)])
            return produced
        }
        onChange?()
        return result
    }

    public func reject(_ id: String, note: String = "") throws {
        try db.execute("UPDATE proposals SET status = 'rejected', decided_at = ?, result = ? WHERE id = ? AND status = 'pending'",
                       [.double(Date().timeIntervalSince1970), .text(note), .text(id)])
        guard db.changes > 0 else { throw StoreError.invalid("No pending proposal \(id).") }
        onChange?()
    }

    static func decodeProposal(_ row: SQLRow) -> Proposal? {
        guard let id = row["id"]?.string, let action = Proposal.Action(rawValue: row["action"]?.string ?? ""),
              let payload = decode(ProposalPayload.self, row["payload"]) else { return nil }
        return Proposal(id: id, agent: row["agent"]?.string ?? "", action: action, targetID: row["target_id"]?.string,
                        payload: payload, rationale: row["rationale"]?.string ?? "",
                        status: Proposal.Status(rawValue: row["status"]?.string ?? "") ?? .pending,
                        createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0),
                        decidedAt: row["decided_at"]?.double.map { Date(timeIntervalSince1970: $0) },
                        result: row["result"]?.string ?? "", requestID: row["request_id"]?.string)
    }
}
