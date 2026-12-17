import Foundation

public typealias RecordID = String

/// The single unit of information in CORTEX. Objectives, tenders, ideas, experiments and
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
        updatedAt: Date = Date()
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
    }

    public var isDone: Bool { kind.doneStatuses.contains(status) }

    /// Re-categorise a record, keeping its status if the new kind supports it.
    public mutating func change(kind newKind: RecordKind) {
        guard newKind != kind else { return }
        kind = newKind
        if !newKind.statuses.contains(status) { status = newKind.defaultStatus }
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
public enum Relation: String, CaseIterable, Codable, Sendable, Identifiable {
    case related, supports, partOf, involves, validates, informs, blocks

    public var id: String { rawValue }

    public var forward: String {
        switch self {
        case .related: "related to"
        case .supports: "supports"
        case .partOf: "part of"
        case .involves: "involves"
        case .validates: "validates"
        case .informs: "informs"
        case .blocks: "blocks"
        }
    }

    public var inverse: String {
        switch self {
        case .related: "related to"
        case .supports: "supported by"
        case .partOf: "contains"
        case .involves: "involved in"
        case .validates: "validated by"
        case .informs: "informed by"
        case .blocks: "blocked by"
        }
    }
}

public struct Link: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var fromID: RecordID
    public var toID: RecordID
    public var relation: Relation
    public var createdAt: Date

    public init(id: String = UUID().uuidString.lowercased(), fromID: RecordID, toID: RecordID,
                relation: Relation = .related, createdAt: Date = Date()) {
        self.id = id
        self.fromID = fromID
        self.toID = toID
        self.relation = relation
        self.createdAt = createdAt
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
