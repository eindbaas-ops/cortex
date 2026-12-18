import CortexDomain
import Foundation

/// Progressive exploration: deciding which records are on the canvas.
public enum AtlasExploration {
    /// Knowledge Atlas kinds shown when the canvas is opened for the first time.
    public static let atlasKinds: Set<RecordKind> = Set(Area.atlas.kinds)

    /// The first view: the most connected atlas entities and what they connect to directly,
    /// capped so that a large workspace opens as a readable map rather than a hairball.
    public static func initialSet(_ graph: AtlasGraph, filter: AtlasFilter, limit: Int = 60) -> [RecordID] {
        let candidates = graph.nodes.values.filter { filter.allows($0) }
        let ranked = candidates.sorted { a, b in
            let (da, db) = (graph.degree(a.id), graph.degree(b.id))
            return da != db ? da > db : a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
        let core = ranked.filter { atlasKinds.contains($0.kind) && graph.degree($0.id) > 0 }
        let seeds = (core.isEmpty ? ranked.filter { graph.degree($0.id) > 0 } : core).prefix(max(1, limit / 3))
        var out: [RecordID] = []
        var seen = Set<RecordID>()
        func add(_ id: RecordID) { if out.count < limit, seen.insert(id).inserted { out.append(id) } }
        for s in seeds { add(s.id) }
        for s in seeds {
            for n in graph.neighbors(of: s.id, filter: filter).sorted(by: { graph.degree($0) > graph.degree($1) }) { add(n) }
        }
        if out.isEmpty { for n in ranked.prefix(limit) { add(n.id) } }
        return out
    }

    /// Neighbours of `id` that pass the filter and are not on the canvas yet.
    public static func hiddenNeighbors(of id: RecordID, in graph: AtlasGraph, visible: Set<RecordID>,
                                       filter: AtlasFilter) -> Set<RecordID> {
        graph.neighbors(of: id, filter: filter).subtracting(visible)
    }

    /// Neighbours that would disappear when collapsing `id`: on the canvas, not pinned,
    /// and connected to nothing else that stays visible.
    public static func collapsible(_ id: RecordID, in graph: AtlasGraph, layout: CanvasLayout) -> Set<RecordID> {
        let visible = layout.visibleSet
        return graph.neighbors(of: id, filter: layout.filter).filter { n in
            guard visible.contains(n), !layout.pinned.contains(n) else { return false }
            return graph.neighbors(of: n, filter: layout.filter).intersection(visible).subtracting([id]).isEmpty
        }
    }

    /// `id` and its direct neighbours only.
    public static func focus(on id: RecordID, in graph: AtlasGraph, filter: AtlasFilter) -> [RecordID] {
        [id] + graph.neighbors(of: id, filter: filter).sorted { graph.degree($0) > graph.degree($1) }
    }
}
