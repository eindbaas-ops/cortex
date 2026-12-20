import AppKit
import CortexDomain
import SwiftUI

/// The principal destinations. Each fills the window; record lists are a secondary view inside it.
enum Workspace: String, CaseIterable, Identifiable, Hashable {
    case research, library, atlas, education, writing, publications, radars, inbox, review

    var id: String { rawValue }

    static let principal: [Workspace] = [.research, .library, .atlas, .education, .writing, .publications, .radars]
    static let utility: [Workspace] = [.inbox, .review]

    var title: String {
        switch self {
        case .research: "Research"
        case .library: "Library"
        case .atlas: "Knowledge Atlas"
        case .education: "Education"
        case .writing: "Writing"
        case .publications: "Publications"
        case .radars: "Radars"
        case .inbox: "Inbox"
        case .review: "Review"
        }
    }

    var symbol: String {
        switch self {
        case .research: "text.magnifyingglass"
        case .library: "books.vertical"
        case .atlas: "point.3.connected.trianglepath.dotted"
        case .education: "graduationcap"
        case .writing: "pencil.line"
        case .publications: "newspaper"
        case .radars: "dot.radiowaves.left.and.right"
        case .inbox: "tray"
        case .review: "checklist"
        }
    }

    /// Where a workspace opens the first time.
    var defaultScope: SidebarItem {
        switch self {
        case .research: .desk
        case .library: .library
        case .atlas: .atlas
        case .education: .kind(Area.education.kinds[0])
        case .writing: .kind(.manuscript)
        case .publications: .publications
        case .radars: .strategy
        case .inbox: .inbox
        case .review: .proposals
        }
    }

    /// The fixed scopes offered in the workspace's scope bar (library shelves and tags are added live).
    var scopes: [SidebarItem] {
        switch self {
        case .research: [.desk] + Area.research.kinds.map { .kind($0) }
        case .library: [.library]
        case .atlas: Area.atlas.kinds.map { .kind($0) }
        case .education: Area.education.kinds.map { .kind($0) }
        case .writing: Area.writing.kinds.map { .kind($0) }
        case .publications: [.publications]
        case .radars: [.strategy] + Area.secondary.flatMap(\.kinds).map { .kind($0) }
        case .inbox: [.inbox]
        case .review: [.proposals, .unverified, .unconnected, .deleted, .all]
        }
    }

    init(_ item: SidebarItem) {
        switch item {
        case .desk: self = .research
        case .inbox: self = .inbox
        case .atlas: self = .atlas
        case .library, .shelf: self = .library
        case .publications: self = .publications
        case .strategy: self = .radars
        case .proposals, .unverified, .unconnected, .deleted, .all, .tag: self = .review
        case .kind(let k):
            switch k.area {
            case .inbox: self = .inbox
            case .research: self = .research
            case .library: self = .library
            case .atlas: self = .atlas
            case .writing: self = .writing
            case .education: self = .education
            case .strategy, .opportunities, .ventures, .knowledge: self = .radars
            }
        }
    }
}

enum RecordViewMode: String, CaseIterable, Identifiable {
    case list, table
    var id: String { rawValue }
}

/// How a workspace is shown: its own composed overview, or the record list or table.
enum Presentation: String, CaseIterable, Identifiable {
    case overview, list, table
    var id: String { rawValue }
}

extension Workspace {
    /// What the overview is, named for the picker.
    var overviewTitle: String {
        switch self {
        case .atlas: "Canvas"
        case .research, .radars: "Overview"
        case .library, .writing, .education, .inbox: "Gallery"
        case .publications, .review: "Board"
        }
    }

    var overviewSymbol: String {
        switch self {
        case .atlas: "point.3.connected.trianglepath.dotted"
        case .research, .radars: "square.grid.2x2"
        case .library, .writing, .education, .inbox: "square.grid.3x2"
        case .publications, .review: "rectangle.split.3x1"
        }
    }
}

extension SidebarItem {
    /// Short label for the scope bar.
    var scopeTitle: String {
        switch self {
        case .desk: "Desk"
        case .library: "All Sources"
        case .strategy: "Overview"
        case .all: "All Records"
        case .proposals: "Agent Proposals"
        default: title
        }
    }
}

/// The window's content beside the sidebar: the selected workspace, full width.
struct WorkspaceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let w = model.workspace
        Group {
            if model.presentation(w) == .overview {
                if let id = model.trail.last {
                    RecordWorld(recordID: id).id(id)
                } else {
                    home(w)
                }
            } else {
                RecordWorkspace()
            }
        }
        // The split view sizes its columns from the detail's ideal size. A long title or a tall
        // board then pushed the sidebar and the page out of view, so report a fixed modest ideal.
        .frame(minWidth: 0, idealWidth: 700, maxWidth: .infinity, minHeight: 0, idealHeight: 500, maxHeight: .infinity)
        .toolbar {
            ToolbarItem(placement: .navigation) { ViewModePicker() }
        }
    }

    @ViewBuilder
    private func home(_ w: Workspace) -> some View {
        switch w {
        case .atlas: AtlasWorkspace(canvas: model.atlas)
        case .research: ResearchHome()
        case .library: LibraryHome()
        case .education: EducationHome()
        case .writing: WritingHome()
        case .publications: PublicationsHome()
        case .radars: RadarsHome()
        case .inbox: InboxHome()
        case .review: ReviewHome()
        }
    }
}

/// Overview (canvas, gallery or board), then list and table as secondary views.
struct ViewModePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let w = model.workspace
        Picker("View", selection: Binding<Presentation>(
            get: { model.presentation(w) },
            set: { model.setPresentation($0, for: w) })) {
            Label(w.overviewTitle, systemImage: w.overviewSymbol).tag(Presentation.overview)
            Label("List", systemImage: "list.bullet").tag(Presentation.list)
            Label("Grid", systemImage: "tablecells").tag(Presentation.table)
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .help("\(w.overviewTitle), list or editable grid with saved views (⌃⌘1–3)")
    }
}

/// A workspace shown through its records: scope bar, then list (or table, or the workspace's
/// own overview) beside the editor.
struct RecordWorkspace: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if usesGrid {
            GridWorkspace()
        } else {
            split
        }
    }

    /// Record scopes open in the editable grid; overviews such as the desk keep their own view.
    private var usesGrid: Bool {
        guard model.mode(model.workspace) == .table, !model.focusMode else { return false }
        switch model.selection {
        case .desk, .publications, .proposals, .deleted, .strategy, nil: return false
        default: return true
        }
    }

    private var split: some View {
        VStack(spacing: 0) {
            if !model.focusMode {
                ScopeBar()
                Divider()
            }
            if model.focusMode {
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ResizableSplit(key: "split.\(model.workspace.rawValue).\(splitKind)", defaultWidth: contentWidth) {
                    content
                } trailing: {
                    detail
                }
            }
        }
    }

    /// Lists, tables and overviews keep their own width.
    private var splitKind: String {
        switch model.selection {
        case .desk, .strategy, .publications, .proposals, .deleted: "overview"
        default: model.mode(model.workspace).rawValue
        }
    }

    private var contentWidth: CGFloat {
        switch model.selection {
        case .desk, .strategy: 560
        default: model.mode(model.workspace) == .table ? 620 : 340
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.selection {
        case .desk: DeskView()
        case .publications: PublicationsList()
        case .proposals: ProposalsList()
        case .deleted: DeletedList()
        case .strategy: DashboardView()
        default:
            if model.mode(model.workspace) == .table { RecordTableView() } else { RecordListView() }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection {
        case .proposals:
            if let id = model.selectedProposalID { ProposalDetail(proposalID: id).id(id) } else { placeholder("Select a proposal", "sparkles") }
        case .deleted:
            if let id = model.selectedRevisionID { DeletedDetail(revisionID: id).id(id) } else { placeholder("Select a deleted record", "trash") }
        case .publications:
            if let r = model.record(model.selectedRecordID), r.kind == .manuscript {
                PublicationPanel(manuscript: r).id(r.id)
            } else {
                placeholder("Select a manuscript", "newspaper")
            }
        default:
            if let r = model.record(model.selectedRecordID) {
                if r.kind == .manuscript {
                    WritingStudio(record: r, model: model).id(r.id)
                } else {
                    RecordEditor(record: r, model: model).id(r.id)
                }
            } else {
                placeholder("Nothing selected", "books.vertical", "Capture with ⌘K, or choose a record.")
            }
        }
    }

    private func placeholder(_ title: String, _ symbol: String, _ text: String = "") -> some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(text))
    }
}

/// The scopes of the current workspace as a quiet row of tabs.
struct ScopeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let w = model.workspace
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(scopes(w), id: \.self) { chip($0) }
                if w == .review {
                    let tags = model.tags()
                    if !tags.isEmpty {
                        Menu {
                            ForEach(tags, id: \.name) { t in Button("#\(t.name)  (\(t.count))") { model.selection = .tag(t.name) } }
                        } label: {
                            Text(isTag ? (model.selection?.title ?? "Tags") : "Tags")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .padding(.horizontal, 8)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }

    private var isTag: Bool {
        if case .tag = model.selection { return true }
        return false
    }

    private func scopes(_ w: Workspace) -> [SidebarItem] {
        guard w == .library else { return w.scopes }
        let shelves = SourceType.Shelf.allCases.filter { model.count(.shelf($0)) > 0 }.map { SidebarItem.shelf($0) }
        return [.library] + shelves + [.kind(.annotation)]
    }

    private func chip(_ item: SidebarItem, label: String? = nil) -> some View {
        let selected = model.selection == item
        let count = item.isSpecialView ? 0 : model.count(item)
        return Button { model.selection = item } label: {
            HStack(spacing: 5) {
                Text(label ?? item.scopeTitle)
                if count > 0 { Text("\(count)").foregroundStyle(.tertiary).monospacedDigit() }
            }
            .font(.system(size: 12, weight: selected ? .semibold : .regular))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(selected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? .primary : .secondary)
    }
}

/// Sortable table of the current scope's records: the secondary, data-dense view.
struct RecordTableView: View {
    @Environment(AppModel.self) private var model
    @State private var order = [KeyPathComparator(\Row.updated, order: .reverse)]

    struct Row: Identifiable {
        let record: Record
        var id: RecordID { record.id }
        var title: String { record.displayTitle }
        var kind: String { record.sourceType?.title ?? record.kind.title }
        var status: String { record.status }
        var integrity: String { record.isAgentGenerated ? "AI-suggested" : (record.verified ? "Verified" : "Unverified") }
        var tags: String { record.tags.joined(separator: ", ") }
        var updated: Date { record.updatedAt }
    }

    var body: some View {
        @Bindable var model = model
        let rows = model.records(for: model.selection).map(Row.init).sorted(using: order)
        Table(rows, selection: $model.selectedRecordID, sortOrder: $order) {
            TableColumn("Title", value: \.title) { r in
                Label { Text(r.title).lineLimit(1) } icon: {
                    Image(systemName: r.record.sourceType?.symbol ?? r.record.kind.symbol).foregroundStyle(Theme.accent)
                }
            }
            .width(min: 200, ideal: 320)
            TableColumn("Type", value: \.kind).width(min: 70, ideal: 110)
            TableColumn("Status", value: \.status).width(min: 60, ideal: 90)
            TableColumn("Integrity", value: \.integrity) { r in
                Text(r.integrity).foregroundStyle(r.integrity == "Verified" ? Color.secondary : (r.record.isAgentGenerated ? .purple : .orange))
            }
            .width(min: 70, ideal: 90)
            TableColumn("Tags", value: \.tags).width(min: 60, ideal: 120)
            TableColumn("Updated", value: \.updated) { r in
                Text(r.updated, format: .dateTime.day().month(.abbreviated).year())
            }
            .width(min: 80, ideal: 100)
        }
        .contextMenu(forSelectionType: RecordID.self) { ids in
            if let id = ids.first, let r = model.record(id) { RecordContextMenu(record: r) }
        }
        .overlay {
            if rows.isEmpty {
                if model.searchText.isEmpty {
                    ContentUnavailableView("No \(model.selection?.title ?? "records")", systemImage: model.selection?.symbol ?? "tray")
                } else {
                    ContentUnavailableView.search(text: model.searchText)
                }
            }
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search  (#tag, kind:theory)")
        .navigationTitle(model.selection?.title ?? "Records")
        .navigationSubtitle("\(rows.count)")
        .toolbar {
            Button { model.newRecord() } label: { Label("New", systemImage: "plus") }
                .help("New \(model.selection?.newRecordKind.title ?? "record") (⌘N)")
        }
    }
}

/// A list beside its detail, with a divider you can drag. The width is remembered per workspace and view.
struct ResizableSplit<Leading: View, Trailing: View>: View {
    let key: String
    let defaultWidth: CGFloat
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    @AppStorage private var stored: Double
    @State private var dragStart: Double?

    init(key: String, defaultWidth: CGFloat, @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.key = key
        self.defaultWidth = defaultWidth
        self.leading = leading
        self.trailing = trailing
        _stored = AppStorage(wrappedValue: Double(defaultWidth), key)
    }

    var body: some View {
        GeometryReader { geo in
            let width = min(max(stored, 260), max(geo.size.width - 420, 260))
            HStack(spacing: 0) {
                leading().frame(width: width)
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
                    .overlay {
                        Color.clear
                            .frame(width: 9)
                            .contentShape(Rectangle())
                            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                            .gesture(DragGesture(minimumDistance: 1)
                                .onChanged { v in
                                    let start = dragStart ?? width
                                    dragStart = start
                                    stored = min(max(start + v.translation.width, 260), max(geo.size.width - 420, 260))
                                }
                                .onEnded { _ in dragStart = nil })
                    }
                trailing().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
