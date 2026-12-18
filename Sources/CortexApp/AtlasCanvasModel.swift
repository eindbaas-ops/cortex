import CortexCanvas
import CortexDomain
import CortexStore
import Foundation
import Observation

/// State of the Knowledge Atlas canvas. Reads records and links; writes only its layout file.
@MainActor
@Observable
final class AtlasCanvasModel {
    static let canvasName = "atlas"
    static let minZoom = 0.2, maxZoom = 2.5

    @ObservationIgnored let layouts: CanvasLayoutStore
    private(set) var graph = AtlasGraph(records: [], links: [])
    var layout: CanvasLayout
    var selected: RecordID?
    var hovered: RecordID?
    /// Size of the canvas on screen, for zooming to fit.
    var viewport = CGSize(width: 900, height: 700)
    /// Bumped to move keyboard focus to the find field.
    var findRequested = 0
    private(set) var saveError: String?

    @ObservationIgnored private var loadedRevision = -1
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(layouts: CanvasLayoutStore) {
        self.layouts = layouts
        self.layout = layouts.load(Self.canvasName) ?? CanvasLayout()
    }

    // MARK: Data

    /// Re-reads records and links when the database changed (app, CLI, agents, imports).
    func reload(from store: RecordStore, revision: Int) {
        guard revision != loadedRevision else { return }
        loadedRevision = revision
        guard let g = try? AtlasGraph.load(from: store) else { return }
        graph = g
        let before = layout
        layout.prune(to: Set(g.nodes.keys))
        if layout.visible.isEmpty, !g.nodes.isEmpty {
            layout.show(AtlasExploration.initialSet(g, filter: layout.filter))
            layout.positions = [:]
            placeAll()
            fit()
        } else {
            placeMissing()
        }
        if let s = selected, g.nodes[s] == nil { selected = nil }
        if layout != before { scheduleSave() }
    }

    /// Records on the canvas that pass the filter, in a stable order.
    var shownIDs: [RecordID] {
        layout.visible.filter { id in graph.nodes[id].map { layout.filter.allows($0) } ?? false }
    }

    var shownEdges: [AtlasEdge] { graph.edges(among: Set(shownIDs), filter: layout.filter) }

    func hiddenNeighborCount(_ id: RecordID) -> Int {
        AtlasExploration.hiddenNeighbors(of: id, in: graph, visible: layout.visibleSet, filter: layout.filter).count
    }

    func neighbors(of id: RecordID) -> Set<RecordID> { graph.neighbors(of: id, filter: layout.filter) }

    // MARK: Exploration

    func select(_ id: RecordID?) { selected = id }

    /// Adds the record's hidden neighbours around it.
    func expand(_ id: RecordID) {
        let new = AtlasExploration.hiddenNeighbors(of: id, in: graph, visible: layout.visibleSet, filter: layout.filter)
        guard !new.isEmpty else { return }
        layout.show(new.sorted { graph.degree($0) > graph.degree($1) })
        placeMissing()
        scheduleSave()
    }

    /// Removes neighbours that only hang off this record (pinned ones stay).
    func collapse(_ id: RecordID) {
        let gone = AtlasExploration.collapsible(id, in: graph, layout: layout)
        guard !gone.isEmpty else { return }
        layout.hide(gone)
        if let s = selected, gone.contains(s) { selected = nil }
        scheduleSave()
    }

    /// Clears the canvas down to this record and its direct connections.
    func focus(on id: RecordID) {
        let keep = AtlasExploration.focus(on: id, in: graph, filter: layout.filter)
        layout.hide(layout.visibleSet.subtracting(keep))
        layout.show(keep)
        placeMissing()
        selected = id
        center(on: id)
        scheduleSave()
    }

    func hide(_ id: RecordID) {
        layout.hide([id])
        if selected == id { selected = nil }
        scheduleSave()
    }

    /// Puts a record on the canvas (if needed), selects it and scrolls to it.
    func reveal(_ id: RecordID) {
        guard graph.nodes[id] != nil else { return }
        if !layout.visibleSet.contains(id) {
            layout.show([id])
            placeMissing()
            scheduleSave()
        }
        if let n = graph.nodes[id], !layout.filter.allows(n) {
            layout.filter = AtlasFilter()   // a filtered-out record was asked for: show everything again
            placeMissing()
        }
        selected = id
        center(on: id)
    }

    /// Adds the starting set for the current filter to what is already shown.
    func addMatching() {
        layout.show(AtlasExploration.initialSet(graph, filter: layout.filter))
        placeMissing()
        fit()
        scheduleSave()
    }

    /// Back to a fresh map: starting set, automatic positions, nothing pinned. Filters are kept.
    func reset() {
        let filter = layout.filter
        let inspector = layout.showInspector
        layout = CanvasLayout()
        layout.filter = filter
        layout.showInspector = inspector
        layout.show(AtlasExploration.initialSet(graph, filter: filter))
        placeAll()
        fit()
        selected = nil
        scheduleSave()
    }

    // MARK: Positions

    func position(_ id: RecordID) -> CanvasPoint? { layout.positions[id] }

    func move(_ id: RecordID, to p: CanvasPoint) { layout.positions[id] = p }

    func endMove(_ id: RecordID) {
        layout.pinned.insert(id)
        scheduleSave()
    }

    func unpin(_ id: RecordID) {
        layout.pinned.remove(id)
        scheduleSave()
    }

    /// Re-runs automatic layout from the current positions; records you placed by hand stay put.
    func tidy() {
        let ids = shownIDs
        guard !ids.isEmpty else { return }
        let result = ForceLayout.place(ids, edges: shownEdges.map { ($0.from, $0.to) },
                                       existing: layout.positions, fixed: layout.pinned)
        layout.positions.merge(result) { $1 }
        scheduleSave()
    }

    private func placeMissing() {
        let ids = shownIDs
        let missing = ids.filter { layout.positions[$0] == nil }
        guard !missing.isEmpty else { return }
        let fixed = Set(ids).subtracting(missing)
        let result = ForceLayout.place(ids, edges: shownEdges.map { ($0.from, $0.to) },
                                       existing: layout.positions, fixed: fixed)
        for id in missing { layout.positions[id] = result[id] }
    }

    private func placeAll() {
        let ids = shownIDs
        layout.positions = ForceLayout.place(ids, edges: shownEdges.map { ($0.from, $0.to) }, existing: [:], fixed: [])
    }

    // MARK: Viewport

    func zoom(by factor: Double, around anchor: CGPoint? = nil) {
        let old = layout.zoom
        let new = min(max(old * factor, Self.minZoom), Self.maxZoom)
        guard new != old else { return }
        if let anchor {   // keep the point under the cursor where it is
            let world = toWorld(anchor, zoom: old)
            layout.center = CanvasPoint(world.x - (anchor.x - viewport.width / 2) / new,
                                        world.y - (anchor.y - viewport.height / 2) / new)
        }
        layout.zoom = new
        scheduleSave()
    }

    func pan(by delta: CGSize) {
        layout.center = CanvasPoint(layout.center.x - delta.width / layout.zoom, layout.center.y - delta.height / layout.zoom)
        scheduleSave()
    }

    func center(on id: RecordID) {
        guard let p = layout.positions[id] else { return }
        layout.center = p
        scheduleSave()
    }

    func zoomToFit() { fit(); scheduleSave() }

    private func fit() {
        let pts = shownIDs.compactMap { layout.positions[$0] }
        guard !pts.isEmpty else { return }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let (minX, maxX, minY, maxY) = (xs.min()!, xs.max()!, ys.min()!, ys.max()!)
        let w = maxX - minX + 260, h = maxY - minY + 140
        layout.zoom = min(max(min(viewport.width / w, viewport.height / h), Self.minZoom), 1.3)
        layout.center = CanvasPoint((minX + maxX) / 2, (minY + maxY) / 2)
    }

    func toScreen(_ p: CanvasPoint) -> CGPoint {
        CGPoint(x: (p.x - layout.center.x) * layout.zoom + viewport.width / 2,
                y: (p.y - layout.center.y) * layout.zoom + viewport.height / 2)
    }

    func toWorld(_ s: CGPoint, zoom: Double? = nil) -> CanvasPoint {
        let z = zoom ?? layout.zoom
        return CanvasPoint((s.x - viewport.width / 2) / z + layout.center.x, (s.y - viewport.height / 2) / z + layout.center.y)
    }

    // MARK: Filter and persistence

    func setFilter(_ f: AtlasFilter) {
        layout.filter = f
        placeMissing()
        if let s = selected, let n = graph.nodes[s], !f.allows(n) { selected = nil }
        scheduleSave()
    }

    func setInspector(_ shown: Bool) {
        layout.showInspector = shown
        scheduleSave()
    }

    /// Writes the layout file shortly after the last change (dragging produces many changes).
    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            self.saveNow()
        }
    }

    func saveNow() {
        do {
            try layouts.save(layout, as: Self.canvasName)
            saveError = nil
        } catch {
            saveError = "Could not save the canvas layout: \(error.localizedDescription)"
        }
    }
}
