import CortexDomain
import CortexStore
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var captureText = ""
    @FocusState private var captureFocused: Bool

    var body: some View {
        let d = { _ = model.revision; return model.perform { try model.store.dashboard() } ?? .init() }()
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text("Strategy & Ventures").font(.largeTitle.bold())
                }
                captureBar

                if d.totalRecords == 0 {
                    emptyState
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)],
                              alignment: .leading, spacing: 16) {
                        Card("Next actions", "checkmark.circle", d.nextActions, empty: "No next actions. Add one with “todo: …”.") { r in
                            ActionRow(record: r)
                        }
                        Card("Upcoming deadlines", "calendar", d.deadlines, empty: "Nothing due in the next 45 days.") { r in
                            DashRow(record: r, showKind: true)
                        }
                        Card("Objectives", "scope", d.objectives, empty: "Set an objective to anchor your work.") { r in
                            ObjectiveRow(record: r)
                        }
                        Card("Active projects", "folder", d.projects, empty: "No active projects.") { r in
                            DashRow(record: r)
                        }
                        Card("Opportunity pipeline", "sparkles", d.pipeline, empty: "No open opportunities or tenders.") { r in
                            DashRow(record: r, showKind: true)
                        }
                        Card("Inbox — to triage", "tray", d.inbox, empty: "Inbox zero.") { r in
                            DashRow(record: r)
                        }
                        Card("Running experiments", "flask", d.experiments, empty: "No experiments running.") { r in
                            DashRow(record: r, showKind: true)
                        }
                        Card("Learning in progress", "graduationcap", d.learning, empty: "No courses in progress.") { r in
                            LearningRow(record: r)
                        }
                        Card("Recently updated", "clock", d.recent, empty: "") { r in
                            DashRow(record: r, showKind: true)
                        }
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("Strategy Overview")
        .navigationSubtitle("\(d.totalRecords) records")
    }

    private var captureBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus.bubble").foregroundStyle(.tint)
            TextField("Capture anything…   idea: · todo: · tender:  #tag  !2  due:2027-01-31", text: $captureText)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($captureFocused)
                .onSubmit {
                    if model.capture(captureText) != nil { captureText = "" }
                    captureFocused = true
                }
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(captureFocused ? Color.accentColor : Color.secondary.opacity(0.3)))
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Welcome to CORTEX").font(.title2.bold())
            Text("Capture first, organise later. Everything you type above lands in the Inbox unless you prefix it with a kind (idea:, tender:, venture:, todo:, course: …). Connect records to objectives, ventures, organisations and opportunities whenever it makes sense.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: 620, alignment: .leading)
            HStack {
                Button("Load sample workspace") { SampleData.load(into: model) }
                Button("Import Obsidian folder…") { model.beginImport(.markdown) }
            }
        }
        .padding(20)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct Card<Row: View>: View {
    @Environment(AppModel.self) private var model
    let title: String
    let symbol: String
    let records: [Record]
    let empty: String
    let row: (Record) -> Row

    init(_ title: String, _ symbol: String, _ records: [Record], empty: String, @ViewBuilder row: @escaping (Record) -> Row) {
        self.title = title
        self.symbol = symbol
        self.records = records
        self.empty = empty
        self.row = row
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: symbol).font(.headline)
                Spacer()
                if !records.isEmpty { Text("\(records.count)").font(.caption).foregroundStyle(.secondary) }
            }
            Divider()
            if records.isEmpty {
                Text(empty).font(.callout).foregroundStyle(.tertiary).padding(.vertical, 4)
            } else {
                ForEach(records.prefix(8)) { r in
                    row(r)
                        .contentShape(Rectangle())
                        .onTapGesture { model.open(r.id) }
                        .padding(.vertical, 2)
                        .background(model.selectedRecordID == r.id ? Color.accentColor.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                }
                if records.count > 8 {
                    Text("+ \(records.count - 8) more").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
    }
}

private struct DashRow: View {
    let record: Record
    var showKind = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: record.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
            Text(record.title.isEmpty ? "Untitled" : record.title).lineLimit(1)
            PriorityMark(priority: record.priority)
            Spacer(minLength: 4)
            if let due = record.dueDate {
                DueLabel(date: due).font(.caption)
            } else {
                Text(showKind ? record.kind.title : record.status).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ActionRow: View {
    @Environment(AppModel.self) private var model
    let record: Record

    var body: some View {
        HStack(spacing: 8) {
            Button { model.setStatus(record, "Done") } label: { Image(systemName: "circle") }
                .buttonStyle(.borderless)
                .help("Mark done")
            Text(record.title.isEmpty ? "Untitled" : record.title).lineLimit(2)
            PriorityMark(priority: record.priority)
            Spacer(minLength: 4)
            if let due = record.dueDate { DueLabel(date: due).font(.caption) }
        }
    }
}

/// Shows how much of the work connected to an objective is closed.
private struct ObjectiveRow: View {
    @Environment(AppModel.self) private var model
    let record: Record

    var body: some View {
        let work = model.connections(record.id).map(\.other).filter { [.project, .action, .venture, .experiment].contains($0.kind) }
        let done = work.filter(\.isDone).count
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(record.title).fontWeight(.medium).lineLimit(2)
                Spacer()
                if let due = record.dueDate { DueLabel(date: due).font(.caption) }
            }
            if work.isEmpty {
                Text(record.fields["measure"].map { "Measure: " + $0 } ?? "No connected work yet")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else {
                ProgressView(value: Double(done), total: Double(work.count)) {
                    Text("\(done) of \(work.count) connected items closed").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct LearningRow: View {
    let record: Record

    var body: some View {
        let progress = record.fields["progress"].flatMap { Double($0.filter { $0.isNumber || $0 == "." }) }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: record.kind.symbol).foregroundStyle(.secondary)
                Text(record.title).lineLimit(1)
                Spacer()
                Text(record.status).font(.caption).foregroundStyle(.secondary)
            }
            if let progress { ProgressView(value: min(progress, 100), total: 100) }
        }
    }
}
