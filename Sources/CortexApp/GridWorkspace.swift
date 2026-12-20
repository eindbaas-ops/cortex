import AppKit
import CortexDomain
import CortexStore
import SwiftUI

extension SidebarItem {
    /// Saved views are kept per scope (e.g. `kind.theory`, `shelf.papers`).
    var viewKey: String {
        switch self {
        case .kind(let k): "kind." + k.rawValue
        case .shelf(let s): "shelf." + s.rawValue
        case .tag(let t): "tag." + t
        default: "\(self)"
        }
    }
}

/// The records of a scope as an editable relational base: grid, gallery or kanban, with
/// saved views, fields, filters, grouping, sorting, bulk edits, an inspector and the agent bar.
struct GridWorkspace: View {
    @Environment(AppModel.self) private var model
    @State private var views: [SavedView] = []
    @State private var working = SavedView.standard(for: [])
    @State private var loadedKey = ""
    @State private var selected: Set<RecordID> = []
    @State private var focused: RecordID?
    @State private var showInspector = true
    @State private var bulk = false
    @State private var naming: String?

    var body: some View {
        let all = model.records(for: model.selection)
        let kinds = scopeKinds(all)
        let engine = ViewEngine(links: { id in model.connections(id) })
        let shown = engine.apply(all, working)
        VStack(spacing: 0) {
            ScopeBar()
            Divider()
            GridToolbar(working: $working, views: views, kinds: kinds, shown: shown.count, total: all.count,
                        selectedCount: selected.count, showInspector: $showInspector,
                        save: save, saveAs: { naming = "" }, delete: deleteView, choose: choose,
                        bulk: { bulk = true }, atlas: showOnAtlas)
            Divider()
            Group {
                switch working.layout {
                case .grid:
                    RecordGrid(records: shown, columns: working.gridColumns, kinds: kinds, groups: engine.group(shown, by: working.groupBy, kinds: kinds),
                               grouped: working.groupBy != nil, selected: $selected, focused: $focused, engine: engine)
                case .gallery:
                    RecordGallery(groups: engine.group(shown, by: working.groupBy, kinds: kinds), grouped: working.groupBy != nil,
                                  selected: $selected, focused: $focused)
                case .kanban:
                    RecordKanban(records: shown, kinds: kinds, column: working.groupBy ?? "status", engine: engine,
                                 selected: $selected, focused: $focused)
                }
            }
            .detailsPanel(isPresented: showInspector && focused != nil) {
                if let id = focused, let r = model.record(id) { GridInspector(record: r, close: { focused = nil }) }
            }
            Divider()
            AgentCommandBar(view: working.name)
        }
        .onAppear { load(kinds) }
        .onChange(of: model.selection) { _, _ in load(scopeKinds(model.records(for: model.selection))) }
        .onChange(of: selected) { _, s in model.gridSelection = shown.map(\.id).filter { s.contains($0) } }
        .onDisappear { model.gridSelection = [] }
        .sheet(isPresented: $bulk) {
            BulkEditSheet(records: shown.filter { selected.contains($0.id) }, kinds: kinds)
        }
        .alert("Save view", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: Binding(get: { naming ?? "" }, set: { naming = $0 }))
            Button("Save") { saveAs(naming ?? "") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keeps these columns, filters, grouping, sorting and layout for \(model.selection?.scopeTitle ?? "this scope").")
        }
    }

    private func scopeKinds(_ records: [Record]) -> [RecordKind] {
        if case .kind(let k) = model.selection { return [k] }
        let present = Set(records.map(\.kind))
        let kinds = RecordKind.allCases.filter { present.contains($0) }
        return kinds.isEmpty ? [.note] : kinds
    }

    private var key: String { model.selection?.viewKey ?? "all" }

    private func load(_ kinds: [RecordKind]) {
        guard loadedKey != key else { return }
        loadedKey = key
        views = model.perform { try model.store.savedViews(scope: key) } ?? []
        let last = UserDefaults.standard.string(forKey: "grid.view.\(key)")
        working = views.first { $0.id == last } ?? SavedView.standard(for: kinds)
        selected = []
        focused = nil
    }

    private func choose(_ v: SavedView?) {
        working = v ?? SavedView.standard(for: scopeKinds(model.records(for: model.selection)))
        UserDefaults.standard.set(working.id, forKey: "grid.view.\(key)")
    }

    private func save() {
        guard let i = views.firstIndex(where: { $0.id == working.id }) else { naming = working.name; return }
        views[i] = working
        model.perform { try model.store.setSavedViews(views, scope: key) }
    }

    private func saveAs(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        var v = working
        v.id = UUID().uuidString.lowercased()
        v.name = n
        views.append(v)
        model.perform { try model.store.setSavedViews(views, scope: key) }
        choose(v)
    }

    private func deleteView() {
        views.removeAll { $0.id == working.id }
        model.perform { try model.store.setSavedViews(views, scope: key) }
        choose(nil)
    }

    private func showOnAtlas() {
        guard let id = focused ?? selected.first else { return }
        model.go(to: .atlas)
        model.setPresentation(.overview, for: .atlas)
        model.back(to: 0)
        model.atlas.reload(from: model.store, revision: model.revision)
        model.atlas.focus(on: id)
    }
}

// MARK: Toolbar

struct GridToolbar: View {
    @Binding var working: SavedView
    let views: [SavedView]
    let kinds: [RecordKind]
    let shown: Int
    let total: Int
    let selectedCount: Int
    @Binding var showInspector: Bool
    let save: () -> Void
    let saveAs: () -> Void
    let delete: () -> Void
    let choose: (SavedView?) -> Void
    let bulk: () -> Void
    let atlas: () -> Void
    @State private var fields = false
    @State private var filters = false

    var body: some View {
        let available = GridColumn.available(for: kinds)
        let stored = views.first { $0.id == working.id }
        HStack(spacing: 10) {
            Menu {
                Button { choose(nil) } label: { check("All records", working.id == "default") }
                ForEach(views) { v in Button { choose(v) } label: { check(v.name, working.id == v.id) } }
                Divider()
                if stored != nil { Button("Update “\(working.name)”", action: save).disabled(stored == working) }
                Button("Save as New View…", action: saveAs)
                if stored != nil { Button("Delete “\(working.name)”", role: .destructive, action: delete) }
            } label: {
                Label(working.name + (stored != nil && stored != working ? " •" : ""), systemImage: "rectangle.stack")
            }
            .fixedSize()
            .help("Saved views of this scope")

            Picker("Layout", selection: $working.layout) {
                ForEach(SavedView.Layout.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.segmented).labelStyle(.iconOnly).fixedSize()
            .help("Grid, gallery or kanban")

            Button { fields.toggle() } label: { Label("Fields", systemImage: "list.bullet.rectangle") }
                .popover(isPresented: $fields, arrowEdge: .bottom) { FieldsPopover(working: $working, available: available, kinds: kinds) }
            Button { filters.toggle() } label: {
                Label(working.filters.isEmpty ? "Filter" : "Filter (\(working.filters.count))", systemImage: "line.3.horizontal.decrease.circle")
            }
            .popover(isPresented: $filters, arrowEdge: .bottom) { FilterPopover(working: $working, available: available, kinds: kinds) }
            Menu {
                Button { working.groupBy = nil } label: { check("No grouping", working.groupBy == nil) }
                ForEach(groupable(available), id: \.id) { c in
                    Button { working.groupBy = c.id } label: { check(c.title(for: kinds), working.groupBy == c.id) }
                }
            } label: { Label(groupTitle, systemImage: "square.stack.3d.up") }
            .fixedSize()
            Menu {
                ForEach(available.filter { if case .links = $0 { return false }; return true }, id: \.id) { c in
                    Button { working.sort = [.init(column: c.id, ascending: working.sort.first?.column == c.id ? !(working.sort.first?.ascending ?? true) : true)] } label: {
                        check(c.title(for: kinds) + (working.sort.first?.column == c.id ? (working.sort.first!.ascending ? " ↑" : " ↓") : ""),
                              working.sort.first?.column == c.id)
                    }
                }
                Divider()
                Button("No sorting") { working.sort = [] }
            } label: { Label(sortTitle, systemImage: "arrow.up.arrow.down") }
            .fixedSize()

            Spacer()
            Text(shown == total ? "\(total) records" : "\(shown) of \(total)").foregroundStyle(.secondary).monospacedDigit()
            if selectedCount > 0 {
                Button(action: bulk) { Label("Edit \(selectedCount)…", systemImage: "square.and.pencil") }
                    .help("Change the selected records together, with a preview first")
            }
            Button(action: atlas) { Image(systemName: "point.3.connected.trianglepath.dotted") }
                .help("Show the focused record on the Knowledge Atlas")
                .disabled(selectedCount == 0 && !showInspector)
            Toggle(isOn: $showInspector) { Image(systemName: "sidebar.trailing") }
                .toggleStyle(.button).help("Record inspector")
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private var groupTitle: String {
        guard let g = working.groupBy, let c = GridColumn(id: g) else { return "Group" }
        return "Group: " + c.title(for: kinds)
    }

    private var sortTitle: String {
        guard let s = working.sort.first, let c = GridColumn(id: s.column) else { return "Sort" }
        return "Sort: " + c.title(for: kinds)
    }

    private func groupable(_ cols: [GridColumn]) -> [GridColumn] {
        cols.filter {
            switch $0 {
            case .title, .updated, .due: false
            case .field(let k): kinds.lazy.flatMap(\.fields).first { $0.key == k }.map { if case .longText = $0.type { false } else { true } } ?? true
            default: true
            }
        }
    }

    private func check(_ title: String, _ on: Bool) -> some View {
        on ? Label(title, systemImage: "checkmark") : Label(title, systemImage: "")
    }
}

struct FieldsPopover: View {
    @Binding var working: SavedView
    let available: [GridColumn]
    let kinds: [RecordKind]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("Shown fields").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(available, id: \.id) { c in
                    Toggle(c.title(for: kinds), isOn: Binding(
                        get: { working.columns.contains(c.id) },
                        set: { on in
                            if on { working.columns.append(c.id) } else if c != .title { working.columns.removeAll { $0 == c.id } }
                        }))
                    .disabled(c == .title)
                }
            }
            .padding(14)
        }
        .frame(width: 260, height: 420)
    }
}

struct FilterPopover: View {
    @Binding var working: SavedView
    let available: [GridColumn]
    let kinds: [RecordKind]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if working.filters.count > 1 {
                Picker("Match", selection: $working.matchAll) {
                    Text("all conditions").tag(true)
                    Text("any condition").tag(false)
                }
                .pickerStyle(.segmented).fixedSize()
            }
            ForEach($working.filters) { $c in
                HStack {
                    Picker("", selection: $c.column) {
                        ForEach(available, id: \.id) { Text($0.title(for: kinds)).tag($0.id) }
                    }
                    .frame(width: 150)
                    Picker("", selection: $c.op) {
                        ForEach(SavedView.Condition.Op.allCases) { Text($0.title).tag($0) }
                    }
                    .frame(width: 140)
                    if c.op.needsValue {
                        TextField("value", text: $c.value).textFieldStyle(.roundedBorder).frame(width: 150)
                    }
                    Button { working.filters.removeAll { $0.id == c.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
                .labelsHidden()
            }
            Button { working.filters.append(.init(column: "status", op: .equals)) } label: {
                Label("Add condition", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            if working.filters.isEmpty { Text("No filter: every record in this scope is shown.").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(14)
        .frame(minWidth: 520)
    }
}

// MARK: Grid

private func width(_ c: GridColumn, _ kinds: [RecordKind]) -> CGFloat {
    switch c {
    case .title: 300
    case .kind, .origin: 130
    case .status, .epistemic: 150
    case .tags: 170
    case .priority, .verified: 80
    case .due, .updated: 110
    case .links: 230
    case .field(let k):
        if case .longText = kinds.lazy.flatMap(\.fields).first(where: { $0.key == k })?.type ?? .text { 280 } else { 170 }
    }
}

struct RecordGrid: View {
    @Environment(AppModel.self) private var model
    let records: [Record]
    let columns: [GridColumn]
    let kinds: [RecordKind]
    let groups: [(key: String, records: [Record])]
    let grouped: Bool
    @Binding var selected: Set<RecordID>
    @Binding var focused: RecordID?
    let engine: ViewEngine

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(groups, id: \.key) { g in
                        if grouped {
                            HStack(spacing: 6) {
                                Text(g.key.isEmpty ? "(empty)" : g.key).font(.callout.weight(.semibold))
                                Text("\(g.records.count)").foregroundStyle(.tertiary).monospacedDigit()
                            }
                            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
                        }
                        ForEach(g.records) { r in
                            RecordGridRow(record: r, columns: columns, kinds: kinds, isSelected: selected.contains(r.id),
                                    isFocused: focused == r.id, engine: engine,
                                    toggle: { if selected.contains(r.id) { selected.remove(r.id) } else { selected.insert(r.id) } },
                                    focus: { focused = r.id })
                            Divider()
                        }
                    }
                    if records.isEmpty {
                        Text("No records match this view.").foregroundStyle(.secondary).padding(20)
                    }
                } header: {
                    header
                }
            }
            .frame(minWidth: 0, alignment: .topLeading)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Toggle("", isOn: Binding(get: { !records.isEmpty && records.allSatisfy { selected.contains($0.id) } },
                                     set: { all in selected = all ? Set(records.map(\.id)) : [] }))
                .toggleStyle(.checkbox).labelsHidden().frame(width: 34)
            Color.clear.frame(width: 26)
            ForEach(columns, id: \.id) { c in
                Text(c.title(for: kinds)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .lineLimit(1).padding(.horizontal, 8)
                    .frame(width: width(c, kinds), alignment: .leading)
                Divider().frame(height: 14)
            }
        }
        .frame(height: 28)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct RecordGridRow: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let columns: [GridColumn]
    let kinds: [RecordKind]
    let isSelected: Bool
    let isFocused: Bool
    let engine: ViewEngine
    let toggle: () -> Void
    let focus: () -> Void

    var body: some View {
        let suggestions = model.pendingProposals(touching: record.id).count
        HStack(spacing: 0) {
            Toggle("", isOn: Binding(get: { isSelected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox).labelsHidden().frame(width: 34)
            Button(action: focus) {
                Image(systemName: suggestions > 0 ? "sparkles" : "arrow.up.left.and.arrow.down.right")
                    .foregroundStyle(suggestions > 0 ? AnyShapeStyle(.purple) : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.borderless).frame(width: 26)
            .help(suggestions > 0 ? "\(suggestions) agent suggestion(s): open to review" : "Open in the inspector")
            ForEach(columns, id: \.id) { c in
                GridCell(record: record, column: c, kinds: kinds, engine: engine)
                    .padding(.horizontal, 8)
                    .frame(width: width(c, kinds), height: 30, alignment: .leading)
                Divider().frame(height: 30)
            }
        }
        .background(isFocused ? Theme.accent.opacity(0.10) : (isSelected ? Color.accentColor.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: focus)
        .contextMenu { RecordContextMenu(record: record) }
    }
}

/// One editable cell. Text edits commit on Return or when focus leaves; Escape cancels.
struct GridCell: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let column: GridColumn
    let kinds: [RecordKind]
    let engine: ViewEngine

    var body: some View {
        switch column {
        case .title:
            TextCell(value: record.title, font: Theme.serif(13.5, .medium)) { v in update { $0.title = v } }
        case .kind:
            Label(record.kind.title, systemImage: record.kind.symbol).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        case .status:
            Menu {
                ForEach(statuses, id: \.self) { s in Button(s) { update { $0.status = s } } }
            } label: { StatusPill(status: record.status) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        case .tags:
            TextCell(value: record.tags.joined(separator: ", ")) { v in
                update { $0.tags = Record.normalise(tags: v.split(separator: ",").map { String($0) }) }
            }
        case .priority:
            Menu {
                ForEach(0...3, id: \.self) { p in Button(p == 0 ? "None" : String(repeating: "!", count: p)) { update { $0.priority = p } } }
            } label: { Text(record.priority == 0 ? "–" : String(repeating: "!", count: record.priority)).foregroundStyle(.orange) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        case .due:
            Text(record.dueDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "").font(.callout)
        case .updated:
            Text(record.updatedAt.formatted(date: .abbreviated, time: .omitted)).font(.callout).foregroundStyle(.secondary)
        case .verified:
            Toggle("", isOn: Binding(get: { record.verified }, set: { v in update { $0.verified = v } }))
                .toggleStyle(.checkbox).labelsHidden().help("Checked and confirmed by me")
        case .epistemic:
            Menu {
                Button("None") { update { $0.epistemic = nil } }
                ForEach(Epistemic.allCases) { e in Button(e.title) { update { $0.epistemic = e } } }
            } label: { Text(record.epistemic?.title ?? "–").font(.callout) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        case .origin:
            Text(record.origin).font(.caption).foregroundStyle(record.isAgentGenerated ? .purple : .secondary).lineLimit(1)
        case .field(let key):
            if let spec = record.kind.fields.first(where: { $0.key == key }) {
                if case .choice(let options) = spec.type {
                    Menu {
                        Button("–") { update { $0.fields[key] = nil } }
                        ForEach(options, id: \.self) { o in Button(o) { update { $0.fields[key] = o } } }
                    } label: { Text(record.fields[key] ?? "–").font(.callout) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                } else {
                    TextCell(value: record.fields[key] ?? "") { v in update { $0.fields[key] = v.isEmpty ? nil : v } }
                }
            } else {
                Text("").frame(maxWidth: .infinity)   // not a field of this kind
            }
        case .links(let relation):
            LinkCell(record: record, relation: relation, links: ViewEngine.linked(engine.links(record.id), relation))
        }
    }

    private var statuses: [String] {
        record.kind == .manuscript ? Workflow.statuses.filter { Workflow.manual.contains($0) } : record.kind.statuses
    }

    private func update(_ change: (inout Record) -> Void) {
        guard var r = model.record(record.id) else { return }
        let before = r
        change(&r)
        guard r != before else { return }
        model.perform { try model.store.save(r) }
    }
}

struct TextCell: View {
    let value: String
    var font: Font = .callout
    let commit: (String) -> Void
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focus: Bool

    var body: some View {
        if editing {
            TextField("", text: $draft)
                .textFieldStyle(.plain).font(font)
                .focused($focus)
                .onSubmit { finish(true) }
                .onExitCommand { finish(false) }
                .onChange(of: focus) { _, f in if !f { finish(true) } }
                .onAppear { focus = true }
        } else {
            Text(value.isEmpty ? " " : value).font(font).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { draft = value; editing = true }
                .help(value.count > 30 ? value : "Double-click to edit")
        }
    }

    private func finish(_ save: Bool) {
        guard editing else { return }
        editing = false
        if save, draft != value { commit(draft.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}

/// Linked records as chips, with a picker to connect more.
struct LinkCell: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let relation: Relation
    let links: [Connection]
    @State private var picking = false

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(links) { c in
                        Button { model.open(c.other.id) } label: {
                            Text(c.other.displayTitle).font(.caption).lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Theme.areaColor(c.other.kind.area).opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                        .help("\(c.outgoing ? relation.forward : relation.inverse) \(c.other.displayTitle)")
                    }
                }
            }
            Button { picking = true } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .popover(isPresented: $picking, arrowEdge: .bottom) {
                    GridLinkPicker(record: record, relation: relation, linked: Set(links.filter(\.outgoing).map(\.other.id)))
                }
        }
    }
}

struct GridLinkPicker: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let relation: Relation
    let linked: Set<RecordID>
    @State private var query = ""

    var body: some View {
        let results = candidates
        VStack(alignment: .leading, spacing: 8) {
            Text("\(record.displayTitle) \(relation.forward) …").font(.caption.weight(.semibold)).lineLimit(2)
            TextField("Search records", text: $query).textFieldStyle(.roundedBorder)
            List(results) { r in
                Button { toggle(r) } label: {
                    HStack {
                        Image(systemName: linked.contains(r.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(linked.contains(r.id) ? Theme.accent : .secondary)
                        Image(systemName: r.kind.symbol).foregroundStyle(Theme.areaColor(r.kind.area))
                        Text(r.displayTitle).lineLimit(1)
                        Spacer()
                        Text(r.kind.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
        .padding(12)
        .frame(width: 380, height: 360)
    }

    private var candidates: [Record] {
        _ = model.revision
        let q = query.trimmingCharacters(in: .whitespaces)
        let base = (q.isEmpty ? model.perform { try model.store.records(.init(limit: 200)) }
                              : model.perform { try model.store.search(q, limit: 100) }) ?? []
        let linkedFirst = base.filter { linked.contains($0.id) } + base.filter { !linked.contains($0.id) }
        return linkedFirst.filter { $0.id != record.id }
    }

    private func toggle(_ r: Record) {
        if linked.contains(r.id) {
            if let c = model.connections(record.id).first(where: { $0.outgoing && $0.other.id == r.id && $0.link.relation == relation }) {
                model.perform { try model.store.unlink(c.link.id) }
            }
        } else {
            model.perform { try model.store.link(record.id, to: r.id, as: relation) }
        }
    }
}

// MARK: Gallery and kanban

struct RecordGallery: View {
    let groups: [(key: String, records: [Record])]
    let grouped: Bool
    @Binding var selected: Set<RecordID>
    @Binding var focused: RecordID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(groups, id: \.key) { g in
                    if grouped { Text(g.key.isEmpty ? "(empty)" : g.key).font(Theme.serif(17, .semibold)) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                        ForEach(g.records) { r in
                            RecordCard(record: r, excerptLines: 3, action: { focused = r.id })
                                .overlay(alignment: .topTrailing) {
                                    Toggle("", isOn: Binding(get: { selected.contains(r.id) },
                                                             set: { on in if on { selected.insert(r.id) } else { selected.remove(r.id) } }))
                                        .toggleStyle(.checkbox).labelsHidden().padding(6)
                                }
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused == r.id ? Theme.accent : .clear, lineWidth: 1.5))
                        }
                    }
                }
            }
            .padding(18)
        }
    }
}

/// Cards in columns by status (or another field); drag a card to change it.
struct RecordKanban: View {
    @Environment(AppModel.self) private var model
    let records: [Record]
    let kinds: [RecordKind]
    let column: String
    let engine: ViewEngine
    @Binding var selected: Set<RecordID>
    @Binding var focused: RecordID?

    var body: some View {
        let lanes = laneKeys
        let byLane = Dictionary(grouping: records) { r in GridColumn(id: column).map { engine.text($0, of: r) } ?? "" }
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(lanes, id: \.self) { lane in
                    let items = byLane[lane] ?? []
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(lane.isEmpty ? "(empty)" : lane).font(.callout.weight(.semibold))
                            Text("\(items.count)").foregroundStyle(.tertiary).monospacedDigit()
                        }
                        ScrollView {
                            VStack(spacing: 8) {
                                ForEach(items) { r in
                                    RecordCard(record: r, excerptLines: 2, action: { focused = r.id })
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused == r.id ? Theme.accent : .clear, lineWidth: 1.5))
                                        .draggable(r.id)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .frame(width: 270, alignment: .top)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
                    .dropDestination(for: String.self) { ids, _ in move(ids, to: lane) }
                }
            }
            .padding(14)
        }
    }

    private var laneKeys: [String] {
        let present = Set(records.map { r in GridColumn(id: column).map { engine.text($0, of: r) } ?? "" })
        if column == "status" {
            let workflow = kinds.count == 1 ? kinds[0].statuses : []
            return workflow + present.subtracting(workflow).sorted()
        }
        if column.hasPrefix("f:"), let spec = kinds.lazy.flatMap(\.fields).first(where: { "f:" + $0.key == column }),
           case .choice(let options) = spec.type {
            return options + present.subtracting(options).sorted()
        }
        return present.sorted()
    }

    private func move(_ ids: [String], to lane: String) -> Bool {
        var moved = false
        for id in ids {
            guard var r = model.record(id) else { continue }
            if column == "status" {
                guard r.kind.statuses.contains(lane), r.kind != .manuscript || Workflow.manual.contains(lane) else {
                    model.message = r.kind == .manuscript ? "Approval and publication happen in the publishing panel, not by dragging."
                                                          : "\(r.kind.title) has no status “\(lane)”."
                    continue
                }
                r.status = lane
            } else if column.hasPrefix("f:") {
                r.fields[String(column.dropFirst(2))] = lane.isEmpty ? nil : lane
            } else {
                continue
            }
            if model.perform({ try model.store.save(r) }) != nil { moved = true }
        }
        return moved
    }
}

// MARK: Inspector and bulk edit

struct GridInspector: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(record.kind.title, systemImage: record.kind.symbol).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Open") { model.setPresentation(.overview, for: model.workspace); model.enter(record.id) }
                    .buttonStyle(.link).font(.caption)
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            SuggestionsPanel(recordID: record.id).padding(10)
            RecordEditor(record: record, model: model).id(record.id)
        }
    }
}

struct BulkEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let records: [Record]
    let kinds: [RecordKind]
    enum Kind: String, CaseIterable, Identifiable { case status = "Set status", field = "Set field", addTag = "Add tag", removeTag = "Remove tag", link = "Connect to"; var id: String { rawValue } }
    @State private var kind = Kind.status
    @State private var status = ""
    @State private var fieldKey = ""
    @State private var value = ""
    @State private var relation = Relation.partOf
    @State private var target: Record?
    @State private var query = ""
    @State private var done: String?

    var body: some View {
        let op = operation
        let changes = op.flatMap { o in model.perform { try model.store.preview(o, on: records) } } ?? []
        let applying = changes.filter { $0.skipped == nil }.count
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit \(records.count) records").font(.title3.weight(.semibold))
            Picker("Change", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            inputs
            Divider()
            Text(op == nil ? "Choose what to change to see a preview." : "Preview: \(applying) will change, \(changes.count - applying) skipped")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            List(changes) { c in
                HStack(alignment: .firstTextBaseline) {
                    Text(c.record.displayTitle).lineLimit(1).frame(width: 220, alignment: .leading)
                    if let s = c.skipped {
                        Text(s).foregroundStyle(.tertiary)
                    } else {
                        Text(c.before.isEmpty ? "–" : c.before).foregroundStyle(.secondary).lineLimit(1)
                        Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                        Text(c.after).lineLimit(1)
                    }
                }
                .font(.callout)
            }
            .frame(minHeight: 200)
            if let done { Text(done).font(.callout).foregroundStyle(.green) }
            HStack {
                Text("Every changed record keeps its previous state in its history.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply to \(applying)") {
                    guard let o = op else { return }
                    if let n = model.perform({ try model.store.apply(o, to: changes) }) { done = "Changed \(n) record(s)." }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(applying == 0)
            }
        }
        .padding(20)
        .frame(width: 640, height: 560)
    }

    @ViewBuilder
    private var inputs: some View {
        switch kind {
        case .status:
            Picker("Status", selection: $status) {
                Text("Choose…").tag("")
                ForEach(Array(Set(kinds.flatMap(\.statuses))).sorted(), id: \.self) { Text($0).tag($0) }
            }
        case .field:
            HStack {
                Picker("Field", selection: $fieldKey) {
                    Text("Choose…").tag("")
                    ForEach(Array(Set(kinds.flatMap(\.fields).map(\.key))).sorted(), id: \.self) { k in
                        Text(kinds.lazy.flatMap(\.fields).first { $0.key == k }?.label ?? k).tag(k)
                    }
                }
                TextField("New value (empty clears it)", text: $value).textFieldStyle(.roundedBorder)
            }
        case .addTag, .removeTag:
            TextField("Tag", text: $value).textFieldStyle(.roundedBorder)
        case .link:
            HStack {
                Picker("Relation", selection: $relation) { ForEach(Relation.research) { Text($0.forward).tag($0) } }.frame(width: 220)
                TextField("Search the record to connect to", text: $query).textFieldStyle(.roundedBorder)
            }
            let hits = query.isEmpty ? [] : (model.perform { try model.store.search(query, limit: 8) } ?? [])
            ForEach(hits) { r in
                Button { target = r; query = "" } label: { Text("\(r.kind.title): \(r.displayTitle)").lineLimit(1) }.buttonStyle(.link)
            }
            if let target { Text("→ \(relation.forward) \(target.displayTitle)").font(.callout) }
        }
    }

    private var operation: BulkOperation? {
        switch kind {
        case .status: status.isEmpty ? nil : .setStatus(status)
        case .field: fieldKey.isEmpty ? nil : .setField(key: fieldKey, value: value)
        case .addTag: value.trimmingCharacters(in: .whitespaces).isEmpty ? nil : .addTag(value)
        case .removeTag: value.trimmingCharacters(in: .whitespaces).isEmpty ? nil : .removeTag(value)
        case .link: target.map { .link(to: $0.id, relation: relation) }
        }
    }
}
