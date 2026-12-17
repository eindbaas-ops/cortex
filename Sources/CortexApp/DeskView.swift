import CortexDomain
import CortexStore
import CortexWriting
import SwiftUI

/// The start screen: what you are researching, writing and studying, and what waits for processing.
struct DeskView: View {
    @Environment(AppModel.self) private var model
    @State private var capture = ""

    var body: some View {
        let desk = model.perform { () -> RecordStore.Desk in _ = model.revision; return try model.store.desk() } ?? .init()
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Research Desk").font(Theme.serif(30, .semibold))
                }
                captureField
                if desk.totalRecords == 0 {
                    emptyState
                } else {
                    if !desk.dossiers.isEmpty { dossiers(desk.dossiers) }
                    if !desk.manuscripts.isEmpty { manuscripts(desk.manuscripts) }
                    if !desk.studying.isEmpty { list("Studying", desk.studying) }
                    attention(desk)
                    if !desk.recent.isEmpty { list("Recently changed", desk.recent) }
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Research Desk")
    }

    private var captureField: some View {
        HStack {
            Image(systemName: "plus.bubble").foregroundStyle(.secondary)
            TextField("Capture a thought, quotation or link…   theory: · q: · hyp: · quote: · source:  #tag", text: $capture)
                .textFieldStyle(.plain)
                .onSubmit {
                    if model.capture(capture) != nil { capture = "" }
                }
        }
        .padding(11)
        .background(.background, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(.quaternary))
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("An empty desk.").font(Theme.serif(20))
            Text("Bring in your dossier and coursework, or open the example dossier to see how questions, hypotheses, theories, sources and a manuscript connect.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Example Dossier") { model.loadExampleDossier() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                Menu("Import…") {
                    Button("Markdown or Obsidian folder…") { model.beginImport(.markdown) }
                    Button("Notion export…") { model.beginImport(.notion) }
                    Button("BibTeX library…") { model.beginImport(.bibtex) }
                }
                .fixedSize()
            }
            Text("The example is tagged #fixture; its sources are unverified placeholders and can be removed in one go.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(20)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func dossiers(_ dossiers: [Record]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Dossiers")
            ForEach(dossiers) { d in
                let summary = model.perform { try model.store.dossierSummary(d.id) }
                Button { model.open(d.id) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(d.displayTitle).font(Theme.serif(19, .semibold)).foregroundStyle(.primary)
                        if let q = d.fields["question"], !q.isEmpty {
                            Text(q).font(Theme.serif(14)).italic().foregroundStyle(.secondary).lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                        if let s = summary {
                            Text(dossierLine(s)).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func dossierLine(_ s: DossierSummary) -> String {
        var parts: [String] = []
        if !s.hypotheses.isEmpty { parts.append("\(s.hypotheses.count) hypotheses and claims") }
        if !s.records(.source).isEmpty { parts.append("\(s.records(.source).count) sources") }
        if !s.openQuestions.isEmpty { parts.append("\(s.openQuestions.count) open questions") }
        if !s.unverified.isEmpty { parts.append("\(s.unverified.count) unverified") }
        return parts.joined(separator: " · ")
    }

    private func manuscripts(_ list: [Record]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Manuscripts")
            ForEach(list) { m in
                Button { model.selection = .kind(.manuscript); model.selectedRecordID = m.id } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "doc.richtext").foregroundStyle(Theme.accent)
                        Text(m.displayTitle).font(Theme.serif(15, .medium)).foregroundStyle(.primary)
                        Spacer()
                        Text(wordLine(m)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        StatusPill(status: m.status)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func wordLine(_ m: Record) -> String {
        let words = WordCount.count(m.body)
        if let t = m.fields["targetWords"].flatMap(Int.init), t > 0 { return "\(words.formatted()) / \(t.formatted()) words" }
        return "\(words.formatted()) words"
    }

    private func attention(_ d: RecordStore.Desk) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("To process")
            HStack(spacing: 18) {
                link("\(d.inboxCount) in Inbox", "tray", .inbox)
                link("\(d.pendingProposals) agent proposals", "sparkles", .proposals)
                link("\(d.unverified) unverified", "exclamationmark.shield", .unverified)
            }
            ForEach(d.inbox) { r in
                Button { model.open(r.id) } label: { RecordRow(record: r) }.buttonStyle(.plain)
            }
        }
    }

    private func link(_ title: String, _ symbol: String, _ item: SidebarItem) -> some View {
        Button { model.selection = item } label: { Label(title, systemImage: symbol) }
            .buttonStyle(.link)
    }

    private func list(_ title: String, _ records: [Record]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title)
            ForEach(records) { r in
                Button { model.open(r.id) } label: { RecordRow(record: r).contentShape(Rectangle()) }.buttonStyle(.plain)
            }
        }
    }
}
