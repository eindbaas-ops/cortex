import Foundation

public typealias RecordID = String

/// The single unit of information in CORTEX. Theories, sources, hypotheses, manuscripts and
/// courses are all records; their kind decides which fields and statuses apply.
public struct Record: Identifiable, Hashable, Codable, Sendable {
    public var id: RecordID
    public var kind: RecordKind
    public var title: String
    public var body: String
    public var status: String
    /// 0 = none, 1 = low, 2 = medium, 3 = high.
    public var priority: Int
    public var dueDate: Date?
    public var fields: [String: String]
    public var tags: [String]
    public var pinned: Bool
    public var createdAt: Date
    public var updatedAt: Date
    /// Optimistic-concurrency counter. 0 means "not loaded from the store": saving it never conflicts.
    public var version: Int
    /// Position in the evidence model (theory, source, interpretation, …).
    public var epistemic: Epistemic?
    /// Who created it: `user`, `cli`, `import`, `fixture` or `agent:<name>`.
    public var origin: String
    /// False for agent suggestions and unchecked imports until a person confirms them.
    public var verified: Bool

    public init(
        id: RecordID = UUID().uuidString.lowercased(),
        kind: RecordKind = .note,
        title: String,
        body: String = "",
        status: String? = nil,
        priority: Int = 0,
        dueDate: Date? = nil,
        fields: [String: String] = [:],
        tags: [String] = [],
        pinned: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        version: Int = 0,
        epistemic: Epistemic?? = nil,
        origin: String = "user",
        verified: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.status = status ?? kind.defaultStatus
        self.priority = priority
        self.dueDate = dueDate
        self.fields = fields
        self.tags = Record.normalise(tags: tags)
        self.pinned = pinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.version = version
        self.epistemic = epistemic ?? kind.defaultEpistemic
        self.origin = origin
        self.verified = verified
    }

    public var isDone: Bool { kind.doneStatuses.contains(status) }
    public var isAgentGenerated: Bool { origin.hasPrefix("agent") }
    public var displayTitle: String { title.isEmpty ? "Untitled" : title }

    /// Source type for library records.
    public var sourceType: SourceType? {
        guard kind == .source else { return nil }
        return fields["sourceType"].flatMap(SourceType.init(rawValue:)) ?? .other
    }

    /// Re-categorise a record, keeping its status if the new kind supports it.
    public mutating func change(kind newKind: RecordKind) {
        guard newKind != kind else { return }
        if epistemic == kind.defaultEpistemic { epistemic = newKind.defaultEpistemic }
        kind = newKind
        if !newKind.statuses.contains(status) { status = newKind.defaultStatus }
    }

    /// True when title, body, status or fields differ: the parts kept in revision history.
    public func contentDiffers(from other: Record) -> Bool {
        title != other.title || body != other.body || status != other.status || fields != other.fields || kind != other.kind
    }

    public static func normalise(tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.compactMap { raw in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .lowercased()
            guard !t.isEmpty, seen.insert(t).inserted else { return nil }
            return t
        }
    }
}

/// How two records relate. Links are stored directed (from → to) but shown from both ends.
/// For evidence, the evidence is the `from` end: "source supports hypothesis".
public enum Relation: String, CaseIterable, Codable, Sendable, Identifiable {
    case related, supports, contradicts, cites, tests, derivesFrom, appliesTo, answers,
         authoredBy, annotates, partOf, involves, informs, validates, blocks

    public var id: String { rawValue }

    public var forward: String {
        switch self {
        case .related: "related to"
        case .supports: "supports"
        case .contradicts: "contradicts"
        case .cites: "cites"
        case .tests: "tests"
        case .derivesFrom: "derives from"
        case .appliesTo: "applies to"
        case .answers: "answers"
        case .authoredBy: "authored by"
        case .annotates: "annotates"
        case .partOf: "part of"
        case .involves: "involves"
        case .informs: "informs"
        case .validates: "validates"
        case .blocks: "blocks"
        }
    }

    public var inverse: String {
        switch self {
        case .related: "related to"
        case .supports: "supported by"
        case .contradicts: "contradicted by"
        case .cites: "cited by"
        case .tests: "tested by"
        case .derivesFrom: "basis for"
        case .appliesTo: "applied by"
        case .answers: "answered by"
        case .authoredBy: "author of"
        case .annotates: "annotated by"
        case .partOf: "contains"
        case .involves: "involved in"
        case .informs: "informed by"
        case .validates: "validated by"
        case .blocks: "blocked by"
        }
    }

    public var isEvidence: Bool { self == .supports || self == .contradicts }

    /// Relations offered first in pickers; the rest come from CORTEX 1.0.
    public static let research: [Relation] = [.related, .supports, .contradicts, .cites, .tests, .derivesFrom,
                                              .appliesTo, .answers, .authoredBy, .annotates, .partOf, .informs]
}

/// How strongly a piece of evidence bears on a claim.
public enum EvidenceStrength: String, CaseIterable, Codable, Sendable, Identifiable {
    case strong, moderate, weak, anecdotal

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var weight: Int {
        switch self {
        case .strong: 3
        case .moderate: 2
        case .weak: 1
        case .anecdotal: 0
        }
    }
}

public struct Link: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var fromID: RecordID
    public var toID: RecordID
    public var relation: Relation
    public var createdAt: Date
    /// Evidence attributes (used with supports / contradicts, optional elsewhere).
    public var strength: EvidenceStrength?
    /// Page, section, paragraph or timestamp in the `from` record.
    public var locator: String
    /// Why it supports or contradicts, and its limitations.
    public var note: String
    public var origin: String

    public init(id: String = UUID().uuidString.lowercased(), fromID: RecordID, toID: RecordID,
                relation: Relation = .related, createdAt: Date = Date(), strength: EvidenceStrength? = nil,
                locator: String = "", note: String = "", origin: String = "user") {
        self.id = id
        self.fromID = fromID
        self.toID = toID
        self.relation = relation
        self.createdAt = createdAt
        self.strength = strength
        self.locator = locator
        self.note = note
        self.origin = origin
    }
}

/// A link seen from one record's point of view.
public struct Connection: Identifiable, Hashable, Sendable {
    public var link: Link
    public var other: Record
    public var outgoing: Bool

    public var id: String { link.id }
    public var label: String { outgoing ? link.relation.forward : link.relation.inverse }

    public init(link: Link, other: Record, outgoing: Bool) {
        self.link = link
        self.other = other
        self.outgoing = outgoing
    }
}
