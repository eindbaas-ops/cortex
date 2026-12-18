import CortexCanvas
import CortexDomain
import SwiftUI

/// The Atlas inspector: what the selected record is, how it connects, and the full editor on demand.
struct AtlasInspector: View {
    @Environment(AppModel.self) private var model
    let canvas: AtlasCanvasModel
    @State private var tab: Tab = .overview

    enum Tab: String, CaseIterable { case overview = "Overview", edit = "Edit" }

    var body: some View {
        if let id = canvas.selected, let record = model.record(id) {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider()
                switch tab {
                case .overview:
                    AtlasRecordOverview(canvas: canvas, record: record, edit: { tab = .edit })
                case .edit:
                    if record.kind == .manuscript {
                        ContentUnavailableView {
                            Label("Manuscripts open in Writing", systemImage: "pencil.line")
                        } actions: {
                            Button("Open in Writing Studio") { model.selection = .kind(.manuscript); model.selectedRecordID = record.id }
                        }
                    } else {
                        RecordEditor(record: record, model: model).id(record.id)
                    }
                }
            }
        } else {
            AtlasCanvasSummary(canvas: canvas)
        }
    }
}

/// A compact reading of one record, its integrity, and its connections grouped by relation.
struct AtlasRecordOverview: View {
    @Environment(AppModel.self) private var model
    let canvas: AtlasCanvasModel
    let record: Record
    let edit: () -> Void

    var body: some View {
        let connections = model.connections(record.id)
        let onCanvas = canvas.layout.visibleSet
        let hidden = canvas.hiddenNeighborCount(record.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Label(record.sourceType?.title ?? record.kind.title, systemImage: record.sourceType?.symbol ?? record.kind.symbol)
                            .font(.subheadline)
                            .foregroundStyle(Theme.areaColor(record.kind.area))
                        Spacer()
                        StatusPill(status: record.status)
                    }
                    Text(record.displayTitle)
                        .font(Theme.serif(21, .semibold))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        if let e = record.epistemic { EpistemicBadge(epistemic: e) }
                        VerificationBadge(record: record)
                    }
                }

                if !excerpt.isEmpty {
                    Text(excerpt)
                        .font(Theme.serif(13.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button("Edit", action: edit)
                    Button("Open") { model.enter(record.id) }
                        .help("Open the record full width; the breadcrumb brings you back to the canvas")
                    if hidden > 0 {
                        Button("Show \(hidden) More") { canvas.expand(record.id) }
                            .help("Put the connected records that are not on the canvas yet around this one")
                    }
                    Button("Focus") { canvas.focus(on: record.id) }
                        .help("Clear the canvas down to this record and its direct connections")
                    Spacer()
                    Button { model.linkingRecordID = record.id } label: { Image(systemName: "link") }
                        .help("Connect to another record (⌘L)")
                }
                .controlSize(.small)

                if connections.isEmpty {
                    Text("No connections yet. Use the link button to connect this record to a theory, source or question.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(grouped(connections), id: \.label) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                SectionHeader("\(group.label) · \(group.items.count)")
                                ForEach(group.items) { c in
                                    connectionRow(c, onCanvas: onCanvas.contains(c.other.id))
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var excerpt: String {
        let plain = record.body
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("#") && !$0.hasPrefix(">") && !$0.hasPrefix("%%") }
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespaces)
        return plain.count > 420 ? String(plain.prefix(420)) + "…" : plain
    }

    private func grouped(_ cs: [Connection]) -> [(label: String, items: [Connection])] {
        let order = Relation.allCases
        let groups = Dictionary(grouping: cs, by: \.label)
        return groups.map { ($0.key, $0.value.sorted { $0.other.displayTitle < $1.other.displayTitle }) }
            .sorted { a, b in
                let ra = order.firstIndex(of: a.items[0].link.relation) ?? 0
                let rb = order.firstIndex(of: b.items[0].link.relation) ?? 0
                return ra != rb ? ra < rb : a.label < b.label
            }
    }

    private func connectionRow(_ c: Connection, onCanvas: Bool) -> some View {
        Button { canvas.reveal(c.other.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: c.other.sourceType?.symbol ?? c.other.kind.symbol)
                    .foregroundStyle(Theme.areaColor(c.other.kind.area))
                    .frame(width: 15)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.other.displayTitle).lineLimit(2).foregroundStyle(.primary)
                    let detail = [c.link.strength?.title, c.link.locator.isEmpty ? nil : c.link.locator].compactMap { $0 }
                    if !detail.isEmpty {
                        Text(detail.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if !onCanvas {
                    Image(systemName: "plus.circle").foregroundStyle(.tertiary).help("Not on the canvas: click to add it")
                }
            }
            .font(.callout)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}

/// Shown when nothing is selected: what the canvas holds and how to work it.
struct AtlasCanvasSummary: View {
    let canvas: AtlasCanvasModel

    var body: some View {
        let shown = canvas.shownIDs
        let kinds = Dictionary(grouping: shown.compactMap { canvas.graph.nodes[$0] }, by: \.kind)
            .map { ($0.key, $0.value.count) }
            .sorted { $0.1 > $1.1 }
        let unverified = shown.compactMap { canvas.graph.nodes[$0] }.filter { !$0.verified || $0.agentGenerated }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Knowledge Atlas").font(Theme.serif(21, .semibold))
                Text("\(shown.count) of \(canvas.graph.nodes.count) records on the canvas, with \(canvas.shownEdges.count) connections between them.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !kinds.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionHeader("On the canvas")
                        ForEach(kinds, id: \.0) { kind, n in
                            HStack {
                                Label(kind.pluralTitle, systemImage: kind.symbol).foregroundStyle(Theme.areaColor(kind.area))
                                Spacer()
                                Text("\(n)").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                        if unverified > 0 {
                            Text("\(unverified) unverified or AI-suggested (dashed outline).")
                                .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader("Working the canvas")
                    hint("Click", "select a record and see its connections")
                    hint("Double-click", "show the records connected to it (+n)")
                    hint("Drag a record", "place it; it stays where you put it")
                    hint("Drag the background", "move around; pinch or ⌘-scroll to zoom")
                    hint("⇧⌘F", "find a record and bring it onto the canvas")
                    hint("Right-click", "focus, collapse, connect or remove from the canvas")
                }
                Text("Arranging the canvas never changes your records. The layout is saved separately, in Layouts/atlas.json beside the database.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key).font(.callout.weight(.medium)).frame(width: 128, alignment: .leading)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
