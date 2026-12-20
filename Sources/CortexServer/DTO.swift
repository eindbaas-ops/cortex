import CortexDomain
import CortexPublish
import CortexStore
import Foundation

// What the API sends. Field names are the documented contract (docs/API.md).

struct Me: Encodable { var api: String; var agentConfigured: Bool }

struct Brief: Encodable {
    var id: RecordID
    var kind: String
    var kindTitle: String
    var title: String
    var status: String
    var verified: Bool
    var origin: String
    var aiGenerated: Bool
    var citekey: String?
    var sourceType: String?
    var excerpt: String

    init(_ r: Record) {
        id = r.id
        kind = r.kind.rawValue
        kindTitle = r.kind.title
        title = r.displayTitle
        status = r.status
        verified = r.verified
        origin = r.origin
        aiGenerated = r.isAgentGenerated
        citekey = r.fields["citekey"]
        sourceType = r.sourceType?.title
        excerpt = String(r.body.prefix(220))
    }
}

struct RecordDTO: Encodable {
    var id: RecordID
    var kind: String
    var kindTitle: String
    var title: String
    var body: String
    var status: String
    var priority: Int
    var fields: [String: String]
    var tags: [String]
    var version: Int
    var createdAt: Date
    var updatedAt: Date
    var epistemic: String?
    var origin: String
    var verified: Bool
    var aiGenerated: Bool

    init(_ r: Record) {
        id = r.id
        kind = r.kind.rawValue
        kindTitle = r.kind.title
        title = r.title
        body = r.body
        status = r.status
        priority = r.priority
        fields = r.fields
        tags = r.tags
        version = r.version
        createdAt = r.createdAt
        updatedAt = r.updatedAt
        epistemic = r.epistemic?.rawValue
        origin = r.origin
        verified = r.verified
        aiGenerated = r.isAgentGenerated
    }
}

struct ConnectionDTO: Encodable {
    var linkID: String
    var relation: String
    var label: String
    var outgoing: Bool
    var strength: String?
    var locator: String
    var other: Brief
    init(_ c: Connection) {
        linkID = c.link.id
        relation = c.link.relation.rawValue
        label = c.label
        outgoing = c.outgoing
        strength = c.link.strength?.rawValue
        locator = c.link.locator
        other = Brief(c.other)
    }
}

struct ProposalDTO: Encodable {
    var id: String
    var agent: String
    var action: String
    var actionTitle: String
    var summary: String
    /// For record updates: the proposed text, so a dialogue can show the agent's answer.
    var proposedBody: String?
    var rationale: String
    var status: String
    var requestID: String?
    var createdAt: Date

    init(_ p: Proposal, _ store: RecordStore) {
        id = p.id
        agent = p.agent
        action = p.action.rawValue
        actionTitle = p.action.title
        rationale = p.rationale
        status = p.status.rawValue
        requestID = p.requestID
        createdAt = p.createdAt
        proposedBody = [.updateRecord, .reviseManuscript, .createManuscript].contains(p.action) ? p.payload.body : nil
        func title(_ id: RecordID?) -> String { id.flatMap { try? store.record($0) }.map(\.displayTitle) ?? "?" }
        switch p.action {
        case .createRecord: summary = "New \(p.payload.kind ?? "note"): \(p.payload.title ?? "")"
        case .createManuscript: summary = "New manuscript draft: \(p.payload.title ?? "")"
        case .updateRecord, .reviseManuscript: summary = "Change “\(title(p.payload.to ?? p.payload.from))”"
        case .link, .addEvidence:
            let rel = Relation(rawValue: p.payload.relation ?? "")?.forward ?? "related to"
            summary = "\(title(p.payload.from)) \(rel) \(title(p.payload.to))" + (p.payload.strength.map { " (\($0))" } ?? "")
        }
    }
}

struct RecordDetail: Encodable {
    var record: RecordDTO
    var connections: [ConnectionDTO]
    var proposals: [ProposalDTO]
}

struct Conflict: Encodable { var error: String; var current: RecordDTO }

struct CheckpointIn: Decodable { var label: String? }

struct RevisionDTO: Encodable {
    var id: String
    var version: Int
    var reason: String
    var label: String
    var author: String
    var createdAt: Date
    var title: String
    var body: String?
    init(_ r: Revision, body: Bool = false) {
        id = r.id
        version = r.version
        reason = r.reason
        label = r.label
        author = r.author
        createdAt = r.createdAt
        title = r.title
        self.body = body ? r.body : nil
    }
}

struct GraphNode: Encodable { var record: Brief; var depth: Int }
struct EdgeDTO: Encodable { var id: String; var from: RecordID; var to: RecordID; var relation: String; var label: String }
struct GraphDTO: Encodable { var root: RecordID; var nodes: [GraphNode]; var edges: [EdgeDTO] }

struct CitationDTO: Encodable { var source: Brief; var citekey: String; var inline: String; var reference: String }

struct OutlineDTO: Encodable { var level: Int; var title: String; var offset: Int }
struct RenderDTO: Encodable {
    var html: String
    var bibliography: [String]
    var unresolved: [String]
    var unverified: [Brief]
    var words: Int
    var outline: [OutlineDTO]
}

struct RequestDTO: Encodable {
    var id: String
    var instruction: String
    var status: String
    var agent: String
    var note: String
    var createdAt: Date
    var proposals: [ProposalDTO]
    var started: Bool?
    init(_ r: AgentRequest, proposals: [ProposalDTO], started: Bool? = nil) {
        id = r.id
        instruction = r.instruction
        status = r.status.rawValue
        agent = r.agent
        note = r.note
        createdAt = r.createdAt
        self.proposals = proposals
        self.started = started
    }
}

struct AskOut: Encodable { var record: RecordDetail; var request: RequestDTO }

struct ArticleDTO: Encodable { var articleID: String; var publication: Brief?; var manuscript: Brief? }

struct IssueDTO: Encodable { var severity: String; var message: String }
struct PublicationDTO: Encodable {
    var status: String
    var approvedAt: Date?
    var revisionNumber: Int
    var publishedAt: Date?
    var publicURL: String?
    var awaitingConfirmation: Bool
    var issues: [IssueDTO]
}

struct Vocabulary: Encodable {
    struct Field: Encodable { var key: String; var label: String; var type: String; var options: [String]? }
    struct Kind: Encodable { var id: String; var title: String; var area: String; var statuses: [String]; var fields: [Field] }
    struct Rel: Encodable { var id: String; var forward: String; var inverse: String }
    var kinds: [Kind]
    var relations: [Rel]
    /// The slug rule the approval check enforces (a JavaScript-compatible regular expression).
    var slugPattern = PublicationService.slugPattern.pattern
    init() {
        kinds = RecordKind.allCases.map { k in
            Kind(id: k.rawValue, title: k.title, area: k.area.rawValue, statuses: k.statuses, fields: k.fields.map { f in
                switch f.type {
                case .text: Field(key: f.key, label: f.label, type: "text")
                case .url: Field(key: f.key, label: f.label, type: "url")
                case .longText: Field(key: f.key, label: f.label, type: "longText")
                case .choice(let o): Field(key: f.key, label: f.label, type: "choice", options: o)
                }
            })
        }
        relations = Relation.allCases.map { Rel(id: $0.rawValue, forward: $0.forward, inverse: $0.inverse) }
    }
}
