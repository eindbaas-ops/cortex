import CortexDomain
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } content: {
            content
                .navigationSplitViewColumnWidth(min: 300, ideal: contentWidth, max: 900)
        } detail: {
            detail
                .navigationSplitViewColumnWidth(min: 480, ideal: 720)
        }
        .onChange(of: model.focusMode) { _, focus in
            withAnimation(.easeInOut(duration: 0.2)) { columns = focus ? .detailOnly : .all }
        }
        .sheet(isPresented: $model.showCapture) { CaptureSheet() }
        .sheet(item: Binding(get: { model.linkingRecordID.map(IDBox.init) }, set: { model.linkingRecordID = $0?.id })) {
            LinkPicker(sourceID: $0.id)
        }
        .sheet(item: Binding(get: { model.evidenceTargetID.map(IDBox.init) }, set: { model.evidenceTargetID = $0?.id })) {
            AddEvidenceSheet(claimID: $0.id)
        }
        .sheet(item: $model.importRequest) { ImportSheet(request: $0) }
        .sheet(isPresented: $model.showPublishingSettings) { PublishingSettingsSheet() }
        .alert("CORTEX", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }

    private var contentWidth: CGFloat {
        switch model.selection {
        case .desk, .strategy: 560
        default: 340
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
        default: RecordListView()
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

struct IDBox: Identifiable { let id: String }

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sidebar.strategyExpanded") private var strategyExpanded = false
    @AppStorage("sidebar.tagsExpanded") private var tagsExpanded = false
    @AppStorage("sidebar.libraryExpanded") private var libraryExpanded = true
    @AppStorage("sidebar.atlasExpanded") private var atlasExpanded = true

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section {
                row(.desk)
                row(.inbox, model.count(.inbox))
            }
            Section("Research") {
                ForEach(Area.research.kinds) { row(.kind($0), model.count($0)) }
            }
            Section("Library", isExpanded: $libraryExpanded) {
                row(.library, model.count(.library))
                ForEach(SourceType.Shelf.allCases) { shelf in
                    let n = model.count(.shelf(shelf))
                    if n > 0 { row(.shelf(shelf), n) }
                }
                row(.kind(.annotation), model.count(.annotation))
            }
            Section("Knowledge Atlas", isExpanded: $atlasExpanded) {
                ForEach(Area.atlas.kinds) { row(.kind($0), model.count($0)) }
            }
            Section("Writing") {
                row(.kind(.manuscript), model.count(.manuscript))
                row(.publications)
            }
            Section("Education") {
                ForEach(Area.education.kinds) { row(.kind($0), model.count($0)) }
            }
            Section("Review") {
                row(.proposals, model.count(.proposals))
                row(.unverified, model.count(.unverified))
                row(.unconnected)
                row(.deleted)
            }
            Section("Strategy & Ventures", isExpanded: $strategyExpanded) {
                row(.strategy)
                ForEach(Area.secondary.flatMap(\.kinds)) { row(.kind($0), model.count($0)) }
            }
            let tags = model.tags()
            if !tags.isEmpty {
                Section("Tags", isExpanded: $tagsExpanded) {
                    ForEach(tags, id: \.name) { row(.tag($0.name), $0.count) }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            Button { model.showCapture = true } label: {
                Label("Capture", systemImage: "plus.bubble").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .padding(10)
            .help("Quick Capture (⌘K)")
        }
    }

    private func row(_ item: SidebarItem, _ count: Int = 0) -> some View {
        Label(item.title, systemImage: item.symbol)
            .badge(count)
            .tag(item)
    }
}
