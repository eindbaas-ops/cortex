import CortexDomain
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } content: {
            Group {
                if model.selection == .dashboard {
                    DashboardView()
                } else {
                    RecordListView()
                }
            }
            .navigationSplitViewColumnWidth(min: 320, ideal: model.selection == .dashboard ? 560 : 360)
        } detail: {
            if let record = model.record(model.selectedRecordID) {
                RecordEditor(record: record)
                    .id(record.id)
                    .navigationSplitViewColumnWidth(min: 460, ideal: 560)
            } else {
                ContentUnavailableView("Nothing selected", systemImage: "brain",
                                       description: Text("Capture with ⌘K, or pick a record."))
                    .navigationSplitViewColumnWidth(min: 460, ideal: 560)
            }
        }
        .sheet(isPresented: $model.showCapture) { CaptureSheet() }
        .sheet(item: Binding(
            get: { model.linkingRecordID.map(LinkTarget.init) },
            set: { model.linkingRecordID = $0?.id }
        )) { target in
            LinkPicker(sourceID: target.id)
        }
        .alert("CORTEX", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
}

private struct LinkTarget: Identifiable { let id: RecordID }

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section {
                Label("Dashboard", systemImage: "gauge.with.dots.needle.33percent").tag(SidebarItem.dashboard)
                row(.kind(.note), "Inbox", "tray", model.count(.note))
                Label("All Records", systemImage: "square.stack.3d.up").tag(SidebarItem.all)
                Label("Unconnected", systemImage: "circle.dashed").tag(SidebarItem.unconnected)
            }
            ForEach(Area.allCases.filter { $0 != .inbox }) { area in
                Section(area.title) {
                    ForEach(area.kinds) { kind in
                        row(.kind(kind), kind.pluralTitle, kind.symbol, model.count(kind))
                    }
                }
            }
            let tags = model.tags()
            if !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags, id: \.name) { tag in
                        row(.tag(tag.name), tag.name, "number", tag.count)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            Button { model.showCapture = true } label: {
                Label("Quick Capture", systemImage: "plus.bubble").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .padding(10)
            .help("⌘K")
        }
    }

    private func row(_ item: SidebarItem, _ title: String, _ symbol: String, _ count: Int) -> some View {
        Label(title, systemImage: symbol)
            .badge(count)
            .tag(item)
    }
}
