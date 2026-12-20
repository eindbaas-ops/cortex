import CortexDomain
import Foundation

/// What the person was looking at when they asked an agent for help: the workspace, the open
/// dossier and the selected records. Agents read it with `cortex request <id>`.
public struct AgentContext: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public var id: RecordID
        public var kind: String
        public var title: String
        public init(_ r: Record) { id = r.id; kind = r.kind.rawValue; title = r.displayTitle }
    }
    public var workspace: String
    public var view: String
    public var dossier: Item?
    /// The drill-down path (e.g. Research › The Firm › H1).
    public var trail: [Item]
    public var selection: [Item]

    public init(workspace: String, view: String = "", dossier: Record? = nil, trail: [Record] = [], selection: [Record] = []) {
        self.workspace = workspace
        self.view = view
        self.dossier = dossier.map(Item.init)
        self.trail = trail.map(Item.init)
        self.selection = selection.map(Item.init)
    }
}

/// An instruction from the app's command bar, waiting for an agent. Agents answer with proposals
/// (`cortex propose … --request <id>`); nothing changes until the person accepts them.
public struct AgentRequest: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable, CaseIterable { case open, answered, closed }
    public var id: String
    public var instruction: String
    public var context: AgentContext
    public var status: Status
    public var agent: String
    public var note: String
    public var createdAt: Date
    public var closedAt: Date?

    public init(id: String = UUID().uuidString.lowercased(), instruction: String, context: AgentContext,
                status: Status = .open, agent: String = "", note: String = "", createdAt: Date = Date(), closedAt: Date? = nil) {
        self.id = id
        self.instruction = instruction
        self.context = context
        self.status = status
        self.agent = agent
        self.note = note
        self.createdAt = createdAt
        self.closedAt = closedAt
    }
}

extension RecordStore {
    @discardableResult
    public func createAgentRequest(_ r: AgentRequest) throws -> AgentRequest {
        guard !r.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreError.invalid("Say what the agent should do.")
        }
        try db.execute("""
        INSERT INTO agent_requests (id, instruction, context, status, agent, note, created_at, closed_at)
        VALUES (?,?,?,?,?,?,?,?)
        """, [.text(r.id), .text(r.instruction), .text(try Self.json(r.context)), .text(r.status.rawValue), .text(r.agent),
              .text(r.note), .double(r.createdAt.timeIntervalSince1970), r.closedAt.map { .double($0.timeIntervalSince1970) } ?? .null])
        onChange?()
        return r
    }

    public func agentRequests(status: AgentRequest.Status? = nil, limit: Int = 100) throws -> [AgentRequest] {
        let rows = try status.map {
            try db.query("SELECT * FROM agent_requests WHERE status = ? ORDER BY created_at DESC LIMIT \(limit)", [.text($0.rawValue)])
        } ?? db.query("SELECT * FROM agent_requests ORDER BY created_at DESC LIMIT \(limit)")
        return rows.compactMap(Self.decodeRequest)
    }

    public func agentRequest(_ idOrPrefix: String) throws -> AgentRequest? {
        try db.query("SELECT * FROM agent_requests WHERE id = ? OR id LIKE ? ORDER BY created_at DESC LIMIT 2",
                     [.text(idOrPrefix), .text(idOrPrefix + "%")]).compactMap(Self.decodeRequest).first
    }

    /// Marks a request answered (by an agent, with a note) or closed (by the person).
    public func setAgentRequest(_ id: String, status: AgentRequest.Status, agent: String? = nil, note: String? = nil) throws {
        guard var r = try agentRequest(id) else { throw StoreError.notFound("No agent request \(id)") }
        r.status = status
        if let agent, !agent.isEmpty { r.agent = agent }
        if let note, !note.isEmpty { r.note = note }
        try db.execute("UPDATE agent_requests SET status = ?, agent = ?, note = ?, closed_at = ? WHERE id = ?",
                       [.text(r.status.rawValue), .text(r.agent), .text(r.note),
                        status == .closed ? .double(Date().timeIntervalSince1970) : .null, .text(r.id)])
        onChange?()
    }

    public func proposals(requestID: String) throws -> [Proposal] {
        try db.query("SELECT * FROM proposals WHERE request_id = ? ORDER BY created_at", [.text(requestID)])
            .compactMap(Self.decodeProposal)
    }

    /// Pending proposals that would change or connect this record, for showing beside it.
    public func pendingProposals(touching id: RecordID) throws -> [Proposal] {
        try proposals(status: .pending).filter { p in
            p.targetID == id || p.payload.from == id || p.payload.to == id || (p.payload.links ?? []).contains { $0.to == id }
        }
    }

    static func decodeRequest(_ row: SQLRow) -> AgentRequest? {
        guard let id = row["id"]?.string, let context = decode(AgentContext.self, row["context"]) else { return nil }
        return AgentRequest(id: id, instruction: row["instruction"]?.string ?? "", context: context,
                            status: AgentRequest.Status(rawValue: row["status"]?.string ?? "") ?? .open,
                            agent: row["agent"]?.string ?? "", note: row["note"]?.string ?? "",
                            createdAt: Date(timeIntervalSince1970: row["created_at"]?.double ?? 0),
                            closedAt: row["closed_at"]?.double.map { Date(timeIntervalSince1970: $0) })
    }
}
