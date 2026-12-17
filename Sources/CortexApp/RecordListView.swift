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
                    .contextMenu { contextMenu(for: record) }
            }
        }
        .overlay {
            if records.isEmpty {
                if model.searchText.isEmpty {
                    ContentUnavailableView {
                        Label("No \(model.selection?.title ?? "records")", systemImage: model.selection?.newRecordKind.symbol ?? "tray")
                    } description: {
                        Text("Press ⌘N to add one, or ⌘K to capture anything.")
                    }
                } else {
                    ContentUnavailableView.search(text: model.searchText)
                }
            }
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search  (#tag, kind:tender)")
        .navigationTitle(model.selection?.title ?? "Records")
        .navigationSubtitle("\(records.count)")
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $hideDone) { Label("Hide closed", systemImage: "line.3.horizontal.decrease.circle") }
                    .help("Hide completed / closed records")
                Button { model.newRecord() } label: { Label("New", systemImage: "plus") }
                    .help("New \(model.selection?.newRecordKind.title ?? "record") (⌘N)")
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for record: Record) -> some View {
        Menu("Status") {
            ForEach(record.kind.statuses, id: \.self) { s in
                Button(s) { model.setStatus(record, s) }
            }
        }
        Menu("Move to") {
            ForEach(Area.allCases) { area in
                Section(area.title) {
                    ForEach(area.kinds) { k in
                        Button(k.title) {
                            var r = record
                            r.change(kind: k)
                            model.save(r)
                        }
                    }
                }
            }
        }
        Button(record.pinned ? "Unpin" : "Pin") {
            var r = record
            r.pinned.toggle()
            model.save(r)
        }
        Button("Connect to…") { model.linkingRecordID = record.id }
        Divider()
        Button("Delete", role: .destructive) { model.delete(record.id) }
    }
}

struct RecordRow: View {
    let record: Record
    var showKind = true

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: record.kind.symbol)
                .foregroundStyle(record.isDone ? Color.secondary : Color.accentColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if record.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange) }
                    Text(record.title.isEmpty ? "Untitled" : record.title)
                        .fontWeight(.medium)
                        .strikethrough(record.isDone, color: .secondary)
                        .foregroundStyle(record.isDone ? .secondary : .primary)
                        .lineLimit(2)
                    PriorityMark(priority: record.priority)
                }
                HStack(spacing: 6) {
                    if showKind { Text(record.kind.title) }
                    Text(record.status)
                    if let due = record.dueDate { DueLabel(date: due, done: record.isDone) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !record.tags.isEmpty {
                    Text(record.tags.map { "#" + $0 }.joined(separator: " "))
                        .font(.caption2)
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }
}
