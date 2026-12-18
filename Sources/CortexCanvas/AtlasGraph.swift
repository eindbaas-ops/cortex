import CortexDomain
import CortexStore
import Foundation

/// A record as the canvas needs it: identity, kind and the integrity markers shown on a node.
public struct AtlasNode: Identifiable, Hashable, Sendable {
    public let id: RecordID
    public let kind: RecordKind
    public let title: String
    public let verified: Bool
    public let agentGenerated: Bool
    public let epistemic: Epistemic?
    public let sourceType: SourceType?
    public let isDone: Bool

    public init(_ r: Record) {
        id = r.id
        kind = r.kind
        title = r.displayTitle
        verified = r.verified
        agentGenerated = r.isAgentGenerated
        epistemic = r.epistemic
        sourceType = r.sourceType
        isDone = r.isDone
    }
}

/// A stored relationship. Its id is the link id, so edges stay stable across reloads.
public struct AtlasEdge: Identifiable, Hashable, Sendable {
    public let id: String
    public let from: RecordID
    public let to: RecordID
    public let relation: Relation
    public let strength: EvidenceStrength?
    public let locator: String

    public init(_ l: Link) {
        id = l.id
        from = l.fromID
        to = l.toID
        relation = l.relation
        strength = l.strength
        locator = l.locator
    }
}

/// Every stored record and relationship, read-only. The canvas never writes research content.
public struct AtlasGraph: Sendable {
    public private(set) var nodes: [RecordID: AtlasNode] = [:]
    public private(set) var edges: [AtlasEdge] = []
    private var adjacency: [RecordID: [Int]] = [:]   // node → indexes into `edges`

    public init(records: [Record], links: [Link]) {
        for r in records { nodes[r.id] = AtlasNode(r) }
        for l in links where nodes[l.fromID] != nil && nodes[l.toID] != nil && l.fromID != l.toID {
            adjacency[l.fromID, default: []].append(edges.count)
            adjacency[l.toID, default: []].append(edges.count)
            edges.append(AtlasEdge(l))
        }
    }

    public static func load(from store: RecordStore) throws -> AtlasGraph {
        AtlasGraph(records: try store.records(), links: try store.links())
    }

    public func edges(of id: RecordID) -> [AtlasEdge] { (adjacency[id] ?? []).map { edges[$0] } }

    public func neighbors(of id: RecordID, filter: AtlasFilter = .all) -> Set<RecordID> {
        var out = Set<RecordID>()
        for e in edges(of: id) where filter.allows(e.relation) {
            let other = e.from == id ? e.to : e.from
            if let n = nodes[other], filter.allows(n) { out.insert(other) }
        }
        return out
    }

    public func degree(_ id: RecordID) -> Int { adjacency[id]?.count ?? 0 }

    /// Edges whose two ends are both in `ids` and pass the filter.
    public func edges(among ids: Set<RecordID>, filter: AtlasFilter = .all) -> [AtlasEdge] {
        edges.filter { ids.contains($0.from) && ids.contains($0.to) && filter.allows($0.relation) }
    }
}

/// What the canvas shows. Stored with the layout, never in the research database.
public struct AtlasFilter: Codable, Hashable, Sendable {
    /// Areas whose records may appear. Empty means every area.
    public var areas: Set<Area>
    /// Relations drawn and followed when exploring. Empty means every relation.
    public var relations: Set<Relation>
    public var unverifiedOnly: Bool
    public var hideDone: Bool

    public init(areas: Set<Area> = [], relations: Set<Relation> = [], unverifiedOnly: Bool = false, hideDone: Bool = false) {
        self.areas = areas
        self.relations = relations
        self.unverifiedOnly = unverifiedOnly
        self.hideDone = hideDone
    }

    public static let all = AtlasFilter()

    public func allows(_ n: AtlasNode) -> Bool {
        (areas.isEmpty || areas.contains(n.kind.area))
            && (!unverifiedOnly || !n.verified)
            && (!hideDone || !n.isDone)
    }

    public func allows(_ r: Relation) -> Bool { relations.isEmpty || relations.contains(r) }

    public var isActive: Bool { self != .all }
}

/// Relations grouped the way the canvas styles them.
public enum RelationFamily: String, CaseIterable, Sendable {
    case evidence, conflict, citation, derivation, structure, association

    public init(_ r: Relation) {
        switch r {
        case .supports, .validates, .tests: self = .evidence
        case .contradicts, .blocks: self = .conflict
        case .cites, .authoredBy, .annotates: self = .citation
        case .derivesFrom, .appliesTo, .informs, .answers: self = .derivation
        case .partOf, .involves: self = .structure
        case .related: self = .association
        }
    }

    public var title: String {
        switch self {
        case .evidence: "Supports and tests"
        case .conflict: "Contradicts"
        case .citation: "Cites and authorship"
        case .derivation: "Derives, applies, informs"
        case .structure: "Part of"
        case .association: "Related"
        }
    }

    public var relations: [Relation] { Relation.allCases.filter { RelationFamily($0) == self } }
}
