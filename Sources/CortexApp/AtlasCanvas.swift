import AppKit
import CortexCanvas
import CortexDomain
import SwiftUI

/// Knowledge Atlas: the relationship canvas with its inspector.
struct AtlasWorkspace: View {
    @Environment(AppModel.self) private var model
    @Bindable var canvas: AtlasCanvasModel
    @State private var showFilter = false

    var body: some View {
        AtlasCanvasView(canvas: canvas)
            .inspector(isPresented: Binding(get: { canvas.layout.showInspector }, set: { canvas.setInspector($0) })) {
                AtlasInspector(canvas: canvas)
                    .inspectorColumnWidth(min: 300, ideal: 380, max: 620)
            }
            .navigationTitle("Knowledge Atlas")
            .navigationSubtitle(subtitle)
            .toolbar {
                ToolbarItemGroup {
                    Button { showFilter.toggle() } label: {
                        Label("Filter", systemImage: canvas.layout.filter.isActive
                              ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .help("Choose which records and relationships the canvas shows")
                    .popover(isPresented: $showFilter, arrowEdge: .bottom) { AtlasFilterPanel(canvas: canvas) }
                    ControlGroup {
                        Button { canvas.zoom(by: 0.8) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                            .help("Zoom out (⌘−)")
                        Button { canvas.zoomToFit() } label: { Label("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
                            .help("Fit everything on the canvas (⌥⌘9)")
                        Button { canvas.zoom(by: 1.25) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                            .help("Zoom in (⌘=)")
                    }
                    Menu {
                        Button("Tidy Layout") { canvas.tidy() }
                        Button("Add Most-Connected Records") { canvas.addMatching() }
                        Divider()
                        Button("Reset Canvas") { canvas.reset() }
                    } label: { Label("Arrange", systemImage: "circle.grid.cross") }
                    .help("Tidy the layout, or start the map afresh. Records you placed by hand stay where they are when tidying.")
                }
            }
            .onAppear { canvas.reload(from: model.store, revision: model.revision) }
            .onChange(of: model.revision) { _, rev in canvas.reload(from: model.store, revision: rev) }
            .onChange(of: canvas.selected) { _, id in model.selectedRecordID = id }
    }

    private var subtitle: String {
        let shown = canvas.shownIDs.count
        return "\(shown) of \(canvas.graph.nodes.count) records · \(canvas.shownEdges.count) connections"
    }
}

// MARK: - Canvas

struct AtlasCanvasView: View {
    @Environment(AppModel.self) private var model
    @Bindable var canvas: AtlasCanvasModel
    @State private var panOrigin: CanvasPoint?
    @State private var dragOrigin: (id: RecordID, start: CanvasPoint)?
    @State private var zoomOrigin: Double?

    static let space = "atlas"

    var body: some View {
        GeometryReader { geo in
            let shown = canvas.shownIDs
            let focus = focusSet
            ZStack {
                background
                Canvas { ctx, _ in drawEdges(ctx, focus: focus) }
                    .allowsHitTesting(false)
                ForEach(shown, id: \.self) { id in
                    if let node = canvas.graph.nodes[id], let p = canvas.position(id) {
                        nodeView(node, focus: focus)
                            .position(canvas.toScreen(p))
                    }
                }
            }
            .coordinateSpace(name: Self.space)
            .clipped()
            .contentShape(Rectangle())
            .gesture(magnify)
            .background(ScrollWheelHandler(canvas: canvas))
            .overlay(alignment: .topLeading) { AtlasFindField(canvas: canvas).padding(12) }
            .overlay { emptyState }
            .overlay(alignment: .bottomLeading) {
                if let e = canvas.saveError { Text(e).font(.caption).foregroundStyle(.red).padding(12) }
            }
            .onAppear {
                canvas.viewport = geo.size
                canvas.reload(from: model.store, revision: model.revision)
            }
            .onChange(of: geo.size) { _, s in canvas.viewport = s }
        }
    }

    // MARK: Layers

    private var background: some View {
        Rectangle()
            .fill(Color(nsColor: .textBackgroundColor))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
                    .onChanged { v in
                        let origin = panOrigin ?? canvas.layout.center
                        panOrigin = origin
                        canvas.layout.center = CanvasPoint(origin.x - v.translation.width / canvas.layout.zoom,
                                                           origin.y - v.translation.height / canvas.layout.zoom)
                    }
                    .onEnded { _ in panOrigin = nil; canvas.scheduleSave() }
            )
            .onTapGesture { canvas.select(nil) }
    }

    @ViewBuilder
    private var emptyState: some View {
        if canvas.graph.nodes.isEmpty {
            ContentUnavailableView("The atlas is empty", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: Text("Records and the connections between them appear here. Capture with ⌘K or import with ⇧⌘I."))
        } else if canvas.shownIDs.isEmpty {
            ContentUnavailableView {
                Label("Nothing on the canvas", systemImage: "circle.dashed")
            } description: {
                Text(canvas.layout.filter.isActive ? "No record on the canvas matches the filter." : "Find a record above, or add the most-connected ones.")
            } actions: {
                Button("Add Most-Connected Records") { canvas.addMatching() }
            }
        }
    }

    private func nodeView(_ node: AtlasNode, focus: Set<RecordID>?) -> some View {
        let id = node.id
        return AtlasNodeView(node: node,
                             selected: canvas.selected == id,
                             dimmed: focus.map { !$0.contains(id) } ?? false,
                             hiddenNeighbors: canvas.hiddenNeighborCount(id),
                             pinned: canvas.layout.pinned.contains(id),
                             zoom: canvas.layout.zoom,
                             prominent: canvas.graph.degree(id) >= 6)
            .onHover { inside in
                if inside { canvas.hovered = id } else if canvas.hovered == id { canvas.hovered = nil }
            }
            .onTapGesture { canvas.select(id) }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                canvas.select(id)
                if canvas.hiddenNeighborCount(id) > 0 { canvas.expand(id) }
            })
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
                    .onChanged { v in
                        if dragOrigin?.id != id, let p = canvas.position(id) { dragOrigin = (id, p) }
                        guard let o = dragOrigin else { return }
                        canvas.move(id, to: CanvasPoint(o.start.x + v.translation.width / canvas.layout.zoom,
                                                        o.start.y + v.translation.height / canvas.layout.zoom))
                    }
                    .onEnded { _ in
                        dragOrigin = nil
                        canvas.endMove(id)
                    }
            )
            .contextMenu { AtlasNodeMenu(canvas: canvas, id: id) }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let origin = zoomOrigin ?? canvas.layout.zoom
                zoomOrigin = origin
                let target = origin * v.magnification
                canvas.zoom(by: target / canvas.layout.zoom, around: v.startLocation)
            }
            .onEnded { _ in zoomOrigin = nil }
    }

    /// When a record is selected, it and its neighbours stay bright and the rest recede.
    private var focusSet: Set<RecordID>? {
        guard let id = canvas.selected, canvas.graph.nodes[id] != nil else { return nil }
        return canvas.neighbors(of: id).union([id])
    }

    // MARK: Edges

    private func drawEdges(_ ctx: GraphicsContext, focus: Set<RecordID>?) {
        let edges = canvas.shownEdges
        let active = canvas.selected ?? canvas.hovered
        // A hub would sprout dozens of identical labels: then only the hovered connection is labelled.
        let activeDegree = active.map { id in edges.filter { $0.from == id || $0.to == id }.count } ?? 0
        let hovered = canvas.hovered
        let zoom = canvas.layout.zoom
        let compact = zoom < AtlasNodeView.compactBelow
        let half = compact ? CGSize(width: 7, height: 7) : CGSize(width: 95 * zoom, height: 25 * zoom)

        // Several relations between the same two records are fanned out so each stays visible.
        var groups: [String: [AtlasEdge]] = [:]
        for e in edges { groups[[e.from, e.to].sorted().joined(separator: "|"), default: []].append(e) }

        var labels: [(String, CGPoint, Color)] = []
        for (_, group) in groups {
            for (i, e) in group.enumerated() {
                guard let pa = canvas.position(e.from), let pb = canvas.position(e.to) else { continue }
                let a = canvas.toScreen(pa), b = canvas.toScreen(pb)
                let touchesActive = active != nil && (e.from == active || e.to == active)
                let faded = focus != nil && !touchesActive
                let style = EdgeStyle(e)
                let offset = (Double(i) - Double(group.count - 1) / 2) * 22 * max(zoom, 0.5)
                let geometry = EdgeGeometry(from: a, to: b, offset: offset, half: half,
                                            reversed: [e.from, e.to].sorted().first != e.from)
                guard let g = geometry else { continue }
                var path = Path()
                path.move(to: g.start)
                path.addQuadCurve(to: g.end, control: g.control)
                let width = style.width * (touchesActive ? 1.5 : 1) * min(max(zoom, 0.6), 1.4)
                let color = style.color.opacity(faded ? 0.12 : (touchesActive ? 0.95 : style.opacity))
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: style.dash))
                if style.arrow { ctx.fill(arrowhead(at: g.end, from: g.control, size: 6 + width * 1.5), with: .color(color)) }
                let labelled = activeDegree <= 8 || (hovered != nil && hovered != active && (e.from == hovered || e.to == hovered))
                if touchesActive, labelled, !compact {
                    labels.append((e.locator.isEmpty ? e.relation.forward : "\(e.relation.forward) · \(e.locator)", g.mid, style.color))
                }
            }
        }
        for (text, p, color) in labels {
            let resolved = ctx.resolve(Text(text).font(.system(size: 10.5, weight: .medium)).foregroundColor(color))
            let size = resolved.measure(in: CGSize(width: 260, height: 40))
            let rect = CGRect(x: p.x - size.width / 2 - 5, y: p.y - size.height / 2 - 2, width: size.width + 10, height: size.height + 4)
            ctx.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(Color(nsColor: .textBackgroundColor).opacity(0.92)))
            ctx.draw(resolved, at: p)
        }
    }

    private func arrowhead(at tip: CGPoint, from: CGPoint, size: CGFloat) -> Path {
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        var p = Path()
        p.move(to: tip)
        p.addLine(to: CGPoint(x: tip.x - size * cos(angle - .pi / 7), y: tip.y - size * sin(angle - .pi / 7)))
        p.addLine(to: CGPoint(x: tip.x - size * cos(angle + .pi / 7), y: tip.y - size * sin(angle + .pi / 7)))
        p.closeSubpath()
        return p
    }
}

/// Where an edge starts and ends: on the border of each node, bent when several share a pair.
struct EdgeGeometry {
    let start: CGPoint, end: CGPoint, control: CGPoint, mid: CGPoint

    init?(from a: CGPoint, to b: CGPoint, offset: Double, half: CGSize, reversed: Bool) {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = (dx * dx + dy * dy).squareRoot()
        guard len > 1 else { return nil }
        // Perpendicular, oriented the same way for both directions of a pair.
        let sign: Double = reversed ? -1 : 1
        let nx = -dy / len * sign, ny = dx / len * sign
        let c = CGPoint(x: (a.x + b.x) / 2 + nx * offset * 2, y: (a.y + b.y) / 2 + ny * offset * 2)
        func border(_ p: CGPoint, toward q: CGPoint) -> CGPoint {
            let vx = q.x - p.x, vy = q.y - p.y
            let tx = vx == 0 ? .infinity : half.width / abs(vx)
            let ty = vy == 0 ? .infinity : half.height / abs(vy)
            let t = min(tx, ty, 1)
            return CGPoint(x: p.x + vx * t, y: p.y + vy * t)
        }
        start = border(a, toward: c)
        let e = border(b, toward: c)
        // Leave a little air between the arrowhead and the card.
        let ex = e.x - c.x, ey = e.y - c.y, el = max((ex * ex + ey * ey).squareRoot(), 1)
        end = CGPoint(x: e.x - ex / el * 3, y: e.y - ey / el * 3)
        guard (start.x - end.x) * dx + (start.y - end.y) * dy < 0 else { return nil }   // nodes overlap
        control = c
        mid = CGPoint(x: 0.25 * start.x + 0.5 * c.x + 0.25 * end.x, y: 0.25 * start.y + 0.5 * c.y + 0.25 * end.y)
    }
}

/// How each family of relations is drawn. Evidence and conflict carry colour; structure stays quiet.
struct EdgeStyle {
    let color: Color, width: Double, dash: [CGFloat], opacity: Double, arrow: Bool

    init(_ e: AtlasEdge) { self.init(RelationFamily(e.relation), strength: e.strength) }

    init(_ family: RelationFamily, strength: EvidenceStrength? = nil) {
        let extra = Double(strength?.weight ?? 1) * 0.45
        switch family {
        case .evidence: (color, width, dash, opacity, arrow) = (Theme.supports, 1 + extra, [], 0.7, true)
        case .conflict: (color, width, dash, opacity, arrow) = (Theme.contradicts, 1 + extra, [6, 3], 0.75, true)
        case .citation: (color, width, dash, opacity, arrow) = (.secondary, 1, [2, 3], 0.55, true)
        case .derivation: (color, width, dash, opacity, arrow) = (Theme.accent, 1.2, [], 0.6, true)
        case .structure: (color, width, dash, opacity, arrow) = (.secondary, 1, [], 0.3, false)
        case .association: (color, width, dash, opacity, arrow) = (.secondary, 0.8, [1, 3], 0.4, false)
        }
    }
}

// MARK: - Nodes

struct AtlasNodeView: View {
    let node: AtlasNode
    let selected: Bool
    let dimmed: Bool
    let hiddenNeighbors: Int
    let pinned: Bool
    let zoom: Double
    /// Shows its label even when zoomed far out.
    let prominent: Bool

    static let compactBelow = 0.5

    var body: some View {
        Group {
            if zoom < Self.compactBelow { compact } else { card }
        }
        .opacity(dimmed ? 0.3 : 1)
        .help(help)
    }

    private var tint: Color { Theme.areaColor(node.kind.area) }

    /// Drawn at its on-screen size (not scaled up), so text stays sharp at every zoom.
    private var card: some View {
        let z = zoom
        return HStack(alignment: .top, spacing: 8 * z) {
            Image(systemName: node.sourceType?.symbol ?? node.kind.symbol)
                .font(.system(size: 13 * z))
                .foregroundStyle(tint)
                .frame(width: 16 * z)
                .padding(.top, 1 * z)
            VStack(alignment: .leading, spacing: 2 * z) {
                Text(node.title)
                    .font(.system(size: 12.5 * z, weight: .medium))
                    .lineLimit(2)
                    .foregroundStyle(node.isDone ? .secondary : .primary)
                HStack(spacing: 4 * z) {
                    Text(node.sourceType?.title ?? node.kind.title)
                    if node.agentGenerated {
                        Image(systemName: "sparkles").foregroundStyle(.purple)
                    } else if !node.verified {
                        Image(systemName: "exclamationmark.shield").foregroundStyle(.orange)
                    }
                    if pinned { Image(systemName: "pin").foregroundStyle(.tertiary) }
                }
                .font(.system(size: 10 * z))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10 * z)
        .padding(.vertical, 7 * z)
        .frame(width: 190 * z, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9 * z).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(border)
        .overlay(alignment: .topTrailing) { expandBadge.offset(x: 7 * z, y: -7 * z) }
        .shadow(color: .black.opacity(selected ? 0.18 : 0.07), radius: selected ? 6 : 2, y: 1)
        .contentShape(RoundedRectangle(cornerRadius: 9 * z))
    }

    /// Unverified and AI-suggested records get a dashed outline, so their status reads at a glance.
    private var border: some View {
        let dashed = node.agentGenerated || !node.verified
        return RoundedRectangle(cornerRadius: 9 * zoom)
            .strokeBorder(selected ? Theme.accent : tint.opacity(0.45),
                          style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: dashed && !selected ? [4, 3] : []))
    }

    @ViewBuilder
    private var expandBadge: some View {
        if hiddenNeighbors > 0 {
            Text("+\(hiddenNeighbors)")
                .font(.system(size: max(9.5 * zoom, 8.5), weight: .semibold).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(Capsule().strokeBorder(tint.opacity(0.5), lineWidth: 0.8))
                .foregroundStyle(tint)
        }
    }

    private var compact: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint.opacity(node.verified && !node.agentGenerated ? 0.9 : 0.35))
                .overlay(Circle().strokeBorder(selected ? Theme.accent : tint, lineWidth: selected ? 2 : 1))
                .frame(width: 12, height: 12)
            if prominent || selected {
                Text(node.title).font(.system(size: 10.5, weight: .medium)).lineLimit(1).frame(maxWidth: 140, alignment: .leading)
            }
        }
        .fixedSize()
        .contentShape(Rectangle())
    }

    private var help: String {
        var parts = [node.title, node.sourceType?.title ?? node.kind.title]
        if node.agentGenerated { parts.append("AI-suggested") } else if !node.verified { parts.append("Unverified") }
        if hiddenNeighbors > 0 { parts.append("\(hiddenNeighbors) more connections: double-click to show") }
        return parts.joined(separator: " · ")
    }
}

struct AtlasNodeMenu: View {
    @Environment(AppModel.self) private var model
    let canvas: AtlasCanvasModel
    let id: RecordID

    var body: some View {
        let hidden = canvas.hiddenNeighborCount(id)
        Button(hidden > 0 ? "Show \(hidden) Connected Records" : "No Hidden Connections") { canvas.expand(id) }
            .disabled(hidden == 0)
        Button("Hide Records Only Connected Here") { canvas.collapse(id) }
        Button("Focus on This Record") { canvas.focus(on: id) }
        Divider()
        Button("Connect to…") { model.linkingRecordID = id }
        if canvas.layout.pinned.contains(id) { Button("Release Position") { canvas.unpin(id) } }
        Button("Remove from Canvas") { canvas.hide(id) }
        Divider()
        Button("Open Full Record") { model.enter(id) }
    }
}

// MARK: - Find

struct AtlasFindField: View {
    @Environment(AppModel.self) private var model
    let canvas: AtlasCanvasModel
    @State private var text = ""
    @State private var results: [Record] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find or add a record", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { if let first = results.first { pick(first) } }
                    .onExitCommand { text = ""; focused = false }
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            if !results.isEmpty && focused {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(results) { r in
                        Button { pick(r) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: r.sourceType?.symbol ?? r.kind.symbol)
                                    .foregroundStyle(Theme.areaColor(r.kind.area)).frame(width: 16)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.displayTitle).lineLimit(1)
                                    Text(r.kind.title).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if canvas.layout.visibleSet.contains(r.id) {
                                    Text("on canvas").font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(Rectangle())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(width: 300)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
        .onChange(of: text) { _, q in search(q) }
        .onChange(of: canvas.findRequested) { _, _ in focused = true }
    }

    private func search(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = []; return }
        results = Array((model.perform { try model.store.search(q, limit: 30) } ?? []).prefix(8))
    }

    private func pick(_ r: Record) {
        canvas.reveal(r.id)
        text = ""
        focused = false
    }
}

// MARK: - Filter

struct AtlasFilterPanel: View {
    @Bindable var canvas: AtlasCanvasModel

    private static let areas: [Area] = [.research, .library, .atlas, .education, .writing, .inbox]

    var body: some View {
        let f = canvas.layout.filter
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader("Records")
                ForEach(Self.areas) { a in
                    Toggle(isOn: areaBinding([a])) {
                        HStack(spacing: 6) {
                            Circle().fill(Theme.areaColor(a)).frame(width: 8, height: 8)
                            Text(a.title)
                        }
                    }
                }
                Toggle(isOn: areaBinding(Area.secondary)) {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.areaColor(.strategy)).frame(width: 8, height: 8)
                        Text("Strategy & ventures")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader("Relationships")
                ForEach(RelationFamily.allCases, id: \.self) { fam in
                    Toggle(isOn: relationBinding(fam)) {
                        HStack(spacing: 8) {
                            EdgeSample(style: EdgeStyle(fam)).frame(width: 28, height: 8)
                            Text(fam.title)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader("Integrity")
                Toggle("Unverified and AI-suggested only", isOn: Binding(get: { f.unverifiedOnly }, set: { var n = f; n.unverifiedOnly = $0; canvas.setFilter(n) }))
                Toggle("Hide closed records", isOn: Binding(get: { f.hideDone }, set: { var n = f; n.hideDone = $0; canvas.setFilter(n) }))
            }
            HStack {
                Button("Show Everything") { canvas.setFilter(AtlasFilter()) }.disabled(!f.isActive)
                Spacer()
                Button("Add Matching Records") { canvas.addMatching() }
                    .help("Add the most-connected records that pass this filter")
            }
            Text("Filters change what the canvas shows. Your records and connections are not changed.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(width: 300)
    }

    private var allAreas: Set<Area> { Set(Self.areas + Area.secondary) }

    private func areaBinding(_ group: [Area]) -> Binding<Bool> {
        Binding(get: {
            let a = canvas.layout.filter.areas
            return a.isEmpty || a.isSuperset(of: group)
        }, set: { on in
            var f = canvas.layout.filter
            var a = f.areas.isEmpty ? allAreas : f.areas
            if on { a.formUnion(group) } else { a.subtract(group) }
            f.areas = a == allAreas ? [] : a
            canvas.setFilter(f)
        })
    }

    private func relationBinding(_ fam: RelationFamily) -> Binding<Bool> {
        let all = Set(Relation.allCases)
        return Binding(get: {
            let r = canvas.layout.filter.relations
            return r.isEmpty || r.isSuperset(of: fam.relations)
        }, set: { on in
            var f = canvas.layout.filter
            var r = f.relations.isEmpty ? all : f.relations
            if on { r.formUnion(fam.relations) } else { r.subtract(fam.relations) }
            f.relations = r == all ? [] : r
            canvas.setFilter(f)
        })
    }
}

struct EdgeSample: View {
    let style: EdgeStyle
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 1, y: size.height / 2))
            p.addLine(to: CGPoint(x: size.width - 1, y: size.height / 2))
            ctx.stroke(p, with: .color(style.color.opacity(max(style.opacity, 0.6))),
                       style: StrokeStyle(lineWidth: style.width + 0.4, lineCap: .round, dash: style.dash))
        }
    }
}

// MARK: - Scrolling

/// Two-finger scrolling pans the canvas; ⌘-scroll or a mouse wheel zooms around the pointer.
struct ScrollWheelHandler: NSViewRepresentable {
    let canvas: AtlasCanvasModel

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak coordinator = context.coordinator] event in
            guard let c = coordinator, let v = c.view, let window = v.window, event.window === window,
                  !v.isHiddenOrHasHiddenAncestor, v.bounds.width > 0 else { return event }
            let local = v.convert(event.locationInWindow, from: nil)
            guard v.bounds.contains(local) else { return event }
            let point = CGPoint(x: local.x, y: v.isFlipped ? local.y : v.bounds.height - local.y)
            MainActor.assumeIsolated {
                if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
                    let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 120 : event.scrollingDeltaY / 12
                    c.canvas.zoom(by: exp(dy), around: point)
                } else {
                    c.canvas.pan(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
                }
            }
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let m = coordinator.monitor { NSEvent.removeMonitor(m) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(canvas: canvas) }

    final class Coordinator {
        let canvas: AtlasCanvasModel
        weak var view: NSView?
        var monitor: Any?
        init(canvas: AtlasCanvasModel) { self.canvas = canvas }
    }
}
