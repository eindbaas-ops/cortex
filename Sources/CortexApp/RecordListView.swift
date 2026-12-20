import CortexDomain
import SwiftUI

struct RecordListView: View {
    @Environment(AppModel.self) private var model
    @State private var hideDone = false

    var body: some View {
        @Bindable var model = model
        let all = model.records(for: model.selection)
        let records = hideDone ? all.filter { !$0.isDone } : all
        let showKind: Bool = {
            if case .kind = model.selection { return false }
            return true
        }()

        List(selection: $model.selectedRecordID) {
            ForEach(records) { record in
                RecordRow(record: record, showKind: showKind)
                    .tag(record.id)
                    .contextMenu { RecordContextMenu(record: record) }
            }
        }
        .overlay {
            if records.isEmpty {
                if model.searchText.isEmpty {
                    ContentUnavailableView {
                        Label("No \(model.selection?.title ?? "records")", systemImage: model.selection?.symbol ?? "tray")
                    } description: {
                        Text("Press ⌘N to add one, or ⌘K to capture anything.")
                    }
                } else {
                    ContentUnavailableView.search(text: model.searchText)
                }
            }
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search  (#tag, kind:theory)")
        .navigationTitle(model.selection?.title ?? "Records")
        .navigationSubtitle("\(records.count)")
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $hideDone) { Label("Hide closed", systemImage: "line.3.horizontal.decrease.circle") }
                    .help("Hide completed, answered or archived records")
                Button { model.newRecord() } label: { Label("New", systemImage: "plus") }
                    .help("New \(model.selection?.newRecordKind.title ?? "record") (⌘N)")
            }
        }
    }
}

struct RecordContextMenu: View {
    @Environment(AppModel.self) private var model
    let record: Record

    var body: some View {
        Button("Open in Web Composer") { model.openInComposer(record.id) }
        Divider()
        Menu("Status") {
            ForEach(record.kind.statuses, id: \.self) { s in
                Button(s) { model.setStatus(record, s) }
                    .disabled(record.kind == .manuscript && !Workflow.manual.contains(s))
            }
        }
        Menu("Classify as") {
            ForEach(Area.allCases) { area in
                Section(area.isSecondary ? "Strategy & Ventures · \(area.title)" : area.title) {
                    ForEach(area.kinds.filter { $0 != .manuscript }) { k in
                        Button(k.title) { model.change(record, to: k) }
                    }
                }
            }
        }
        let dossiers = model.dossiers().filter { $0.id != record.id }
        if !dossiers.isEmpty {
            Menu("Add to Dossier") {
                ForEach(dossiers) { d in Button(d.displayTitle) { model.addToDossier(record, dossier: d) } }
            }
        }
        Button("Connect to…") { model.linkingRecordID = record.id }
        if record.kind.weighsEvidence { Button("Add Evidence…") { model.evidenceTargetID = record.id } }
        if !record.verified { Button("Mark Verified") { model.setVerified(record, true) } }
        Button(record.pinned ? "Unpin" : "Pin") {
            var r = record
            r.pinned.toggle()
            model.perform { try model.store.save(r) }
        }
        Divider()
        Button("Delete", role: .destructive) { model.delete(record.id) }
    }
}
