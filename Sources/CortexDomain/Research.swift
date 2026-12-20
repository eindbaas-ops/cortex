import Foundation

/// A saved state of a record: autosave checkpoints, named versions, approvals and deletions.
public struct Revision: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var recordID: RecordID
    public var version: Int
    public var kind: RecordKind
    public var title: String
    public var body: String
    public var status: String
    public var fields: [String: String]
    /// `autosave`, `checkpoint`, `approved`, `deleted`, `before-restore`, `agent`, `conflict`, `import`.
    public var reason: String
    public var label: String
    public var author: String
    public var wordCount: Int
    public var createdAt: Date

    public init(id: String = UUID().uuidString.lowercased(), recordID: RecordID, version: Int, kind: RecordKind,
                title: String, body: String, status: String, fields: [String: String], reason: String,
                label: String = "", author: String = "user", wordCount: Int = 0, createdAt: Date = Date()) {
        self.id = id
        self.recordID = recordID
        self.version = version
        self.kind = kind
        self.title = title
        self.body = body
        self.status = status
        self.fields = fields
        self.reason = reason
        self.label = label
        self.author = author
        self.wordCount = wordCount
        self.createdAt = createdAt
    }

    public init(of r: Record, reason: String, label: String = "", author: String = "user") {
        self.init(recordID: r.id, version: r.version, kind: r.kind, title: r.title, body: r.body, status: r.status,
                  fields: r.fields, reason: reason, label: label, author: author, wordCount: WordCount.count(r.body))
    }
}

/// A file kept with a record: a PDF of a source, an image used as a figure.
public struct Attachment: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var recordID: RecordID
    public var filename: String
    public var mime: String
    public var bytes: Int
    public var sha256: String
    public var createdAt: Date

    public init(id: String, recordID: RecordID, filename: String, mime: String, bytes: Int, sha256: String, createdAt: Date) {
        self.id = id
        self.recordID = recordID
        self.filename = filename
        self.mime = mime
        self.bytes = bytes
        self.sha256 = sha256
        self.createdAt = createdAt
    }

    public var isPDF: Bool { mime == "application/pdf" }
    public var isImage: Bool { mime.hasPrefix("image/") }
}

/// A change suggested by an agent. Nothing happens until a person accepts it in CORTEX.
public struct Proposal: Identifiable, Hashable, Codable, Sendable {
    public enum Action: String, Codable, Sendable, CaseIterable {
        case createRecord = "create_record"
        case updateRecord = "update_record"
        case link
        case addEvidence = "add_evidence"
        case reviseManuscript = "revise_manuscript"
        /// A new manuscript. Accepting it creates the manuscript as a Draft, never further along the workflow.
        case createManuscript = "create_manuscript"

        public var title: String {
            switch self {
            case .createRecord: "New record"
            case .updateRecord: "Record update"
            case .link: "New connection"
            case .addEvidence: "Evidence"
            case .reviseManuscript: "Manuscript revision"
            case .createManuscript: "New manuscript draft"
            }
        }
    }

    public enum Status: String, Codable, Sendable { case pending, accepted, rejected }

    public var id: String
    public var agent: String
    public var action: Action
    public var targetID: RecordID?
    public var payload: ProposalPayload
    public var rationale: String
    public var status: Status
    public var createdAt: Date
    public var decidedAt: Date?
    /// Id of what accepting created, or the reviewer's note when rejected.
    public var result: String
    /// The agent request (from the app's command bar) this proposal answers, if any.
    public var requestID: String?

    public init(id: String = UUID().uuidString.lowercased(), agent: String, action: Action, targetID: RecordID? = nil,
                payload: ProposalPayload, rationale: String = "", status: Status = .pending, createdAt: Date = Date(),
                decidedAt: Date? = nil, result: String = "", requestID: String? = nil) {
        self.requestID = requestID
        self.id = id
        self.agent = agent
        self.action = action
        self.targetID = targetID
        self.payload = payload
        self.rationale = rationale
        self.status = status
        self.createdAt = createdAt
        self.decidedAt = decidedAt
        self.result = result
    }
}

/// The content of a proposal. Which fields matter depends on the action; see docs/AGENTS.md.
public struct ProposalPayload: Hashable, Codable, Sendable {
    public var kind: String?
    public var title: String?
    public var body: String?
    public var fields: [String: String]?
    public var tags: [String]?
    public var epistemic: String?
    /// Links from the new (or target) record: `to` plus relation.
    public var links: [ProposedLink]?
    /// For `link` / `add_evidence`: the `from` end (evidence) and `to` end (claim).
    public var from: RecordID?
    public var to: RecordID?
    public var relation: String?
    public var strength: String?
    public var locator: String?
    public var note: String?

    public init(kind: String? = nil, title: String? = nil, body: String? = nil, fields: [String: String]? = nil,
                tags: [String]? = nil, epistemic: String? = nil, links: [ProposedLink]? = nil, from: RecordID? = nil,
                to: RecordID? = nil, relation: String? = nil, strength: String? = nil, locator: String? = nil,
                note: String? = nil) {
        self.kind = kind
        self.title = title
        self.body = body
        self.fields = fields
        self.tags = tags
        self.epistemic = epistemic
        self.links = links
        self.from = from
        self.to = to
        self.relation = relation
        self.strength = strength
        self.locator = locator
        self.note = note
    }
}

public struct ProposedLink: Hashable, Codable, Sendable {
    public var to: RecordID
    public var relation: String

    public init(to: RecordID, relation: String) {
        self.to = to
        self.relation = relation
    }
}

public enum WordCount {
    /// Words of prose in Markdown: ignores private `%% … %%` comments, link targets and syntax.
    public static func count(_ markdown: String) -> Int {
        var text = stripPrivate(markdown)
        text = text.replacingOccurrences(of: #"\]\([^)]*\)"#, with: "]", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[@[^\]]*\]"#, with: " ", options: .regularExpression)
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    /// Removes Obsidian-style private comments (`%% … %%`, possibly over several lines).
    public static func stripPrivate(_ text: String) -> String {
        text.replacingOccurrences(of: #"%%[\s\S]*?%%"#, with: "", options: .regularExpression)
    }
}
