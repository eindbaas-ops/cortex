import CortexDomain
import CortexStore
import CortexWriting
import SwiftUI

/// A record opened as a place of its own, under the breadcrumb trail.
/// What it looks like depends on what it is and on the workspace it was opened from.
struct RecordWorld: View {
    @Environment(AppModel.self) private var model
    let recordID: RecordID

    var body: some View {
        VStack(spacing: 0) {
            if !model.focusMode {
                Breadcrumbs()
                Divider()
            }
            if let r = model.record(recordID) {
                content(r)
            } else {
                ContentUnavailableView {
                    Label("This record no longer exists", systemImage: "trash")
                } description: {
                    Text("It was deleted, here or by the command line. Review ▸ Recently Deleted can restore it.")
                } actions: {
                    Button("Back") { model.back(to: model.trail.count - 1) }
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ r: Record) -> some View {
        switch r.kind {
        case .manuscript where model.workspace == .publications:
            PublicationPanel(manuscript: r).id(r.id)
        case .manuscript:
            WritingStudio(record: r, model: model).id(r.id)
        case .dossier:
            DossierWorkspace(dossier: r)
        case .course, .studyUnit:
            CourseWorkspace(course: r)
        default:
            RecordEditor(record: r, model: model).id(r.id)
        }
    }
}

/// The header shared by deeper workspaces, with the record's own editor one click away.
struct WorldHeader: View {
    let record: Record
    var summary: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(record.kind.title, systemImage: record.kind.symbol)
                    .font(.subheadline)
                    .foregroundStyle(Theme.areaColor(record.kind.area))
                StatusPill(status: record.status)
                if let e = record.epistemic { EpistemicBadge(epistemic: e) }
                VerificationBadge(record: record)
            }
            Text(record.displayTitle)
                .font(Theme.serif(28, .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let summary, !summary.isEmpty {
                Text(summary)
                    .font(Theme.serif(14.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .frame(maxWidth: 820, alignment: .leading)
            }
        }
    }
}

// MARK: - Dossier

/// A research dossier as a board: questions, hypotheses with their evidence, theory, sources,
/// counterarguments and writing, side by side.
struct DossierWorkspace: View {
    @Environment(AppModel.self) private var model
    let dossier: Record
    @State private var showDetails = false

    var body: some View {
        let summary = model.perform { () -> DossierSummary in _ = model.revision; return try model.store.dossierSummary(dossier.id) }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                WorldHeader(record: dossier, summary: dossier.fields["question"].flatMap { $0.isEmpty ? nil : $0 } ?? dossier.plainExcerpt)
                if let s = summary { counts(s) }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 6)
            if let s = summary {
                Board {
                    lane("Questions", tint: Theme.areaColor(.research), s.records(.question)) { RecordCard(record: $0) }
                    BoardColumn(title: "Hypotheses & claims", count: s.hypotheses.count, tint: Theme.supports, width: 310) {
                        ForEach(s.hypotheses, id: \.hypothesis.id) { h in HypothesisCard(summary: h) }
                        addButton("Hypothesis", kind: .researchHypothesis)
                    }
                    lane("Theory & frameworks", tint: Theme.areaColor(.atlas),
                         s.records(.theory) + s.records(.framework) + s.records(.concept) + s.records(.methodology)) {
                        RecordCard(record: $0, titleSize: 13.5)
                    }
                    lane("Sources & findings", tint: Theme.areaColor(.library),
                         s.records(.source) + s.records(.finding) + s.records(.annotation)) {
                        RecordCard(record: $0, subtitle: $0.sourceByline, titleSize: 13.5)
                    }
                    lane("Counterarguments & cases", tint: Theme.contradicts,
                         s.records(.counterargument) + s.records(.caseStudy)) { RecordCard(record: $0, titleSize: 13.5) }
                    lane("Writing", tint: Theme.areaColor(.writing), s.records(.manuscript)) {
                        RecordCard(record: $0, subtitle: "\(WordCount.count($0.body).formatted()) words · \($0.status)", titleSize: 13.5)
                    }
                    let shown: Set<RecordKind> = [.question, .researchHypothesis, .claim, .theory, .framework, .concept, .methodology,
                                                  .source, .finding, .annotation, .counterargument, .caseStudy, .manuscript]
                    let other = s.members.flatMap { $0.value }.filter { !shown.contains($0.kind) }
                    if !other.isEmpty {
                        lane("Also connected", tint: .secondary, other.sorted { $0.kind.title < $1.kind.title }) {
                            RecordCard(record: $0, titleSize: 13.5)
                        }
                    }
                }
            }
        }
        .detailsPanel(isPresented: showDetails) { RecordEditor(record: dossier, model: model).id(dossier.id) }
        .toolbar {
            ToolbarItemGroup {
                Button { showOnAtlas() } label: { Label("Show on Atlas", systemImage: "point.3.connected.trianglepath.dotted") }
                    .help("Open the Knowledge Atlas focused on this dossier and its connections")
                Button { showDetails.toggle() } label: { Label("Details", systemImage: "sidebar.trailing") }
                    .help("Edit the dossier itself")
            }
        }
        .navigationTitle(dossier.displayTitle)
    }

    private func counts(_ s: DossierSummary) -> some View {
        let items: [(Int, String)] = [
            (s.records(.question).count, "questions"), (s.hypotheses.count, "hypotheses"),
            (s.records(.theory).count + s.records(.framework).count + s.records(.concept).count, "theories & concepts"),
            (s.records(.source).count, "sources"), (s.unverified.count, "unverified"),
        ]
        return HStack(spacing: 14) {
            ForEach(items.filter { $0.0 > 0 }, id: \.1) { n, label in
                HStack(spacing: 4) {
                    Text("\(n)").monospacedDigit().fontWeight(.semibold)
                    Text(label).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
    }

    private func lane<Card: View>(_ title: String, tint: Color, _ records: [Record], @ViewBuilder card: @escaping (Record) -> Card) -> some View {
        BoardColumn(title: title, count: records.count, tint: tint) {
            ForEach(records.sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }) { card($0) }
            if title == "Questions" { addButton("Question", kind: .question) }
        }
    }

    private func addButton(_ label: String, kind: RecordKind) -> some View {
        Button {
            let r = Record(kind: kind, title: "")
            if let saved = model.perform({ try model.store.save(r) }) {
                model.addToDossier(saved, dossier: dossier)
                model.enter(saved.id)
            }
        } label: {
            Label("New \(label)", systemImage: "plus").font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 6)
        .padding(.top, 2)
    }

    private func showOnAtlas() {
        model.go(to: .atlas)
        model.setPresentation(.overview, for: .atlas)
        model.back(to: 0)
        model.atlas.reload(from: model.store, revision: model.revision)
        model.atlas.focus(on: dossier.id)
    }
}

/// A hypothesis with its evidence for and against listed underneath.
struct HypothesisCard: View {
    @Environment(AppModel.self) private var model
    let summary: HypothesisSummary

    var body: some View {
        let h = summary.hypothesis
        Button { model.open(h.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: h.kind.symbol).foregroundStyle(Theme.areaColor(h.kind.area))
                    Text(h.kind.title)
                    Spacer()
                    IntegrityMark(record: h)
                }
                .font(.caption).foregroundStyle(.secondary)
                Text(h.displayTitle)
                    .font(Theme.serif(14, .semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                EvidenceBar(balance: summary.balance)
                if !summary.evidence.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(summary.evidence.prefix(5)) { e in
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Image(systemName: e.supports ? "plus.circle" : "minus.circle")
                                    .foregroundStyle(e.supports ? Theme.supports : Theme.contradicts)
                                Text(e.evidence.displayTitle).lineLimit(1)
                                if let s = e.link.strength { Text(s.title).foregroundStyle(.tertiary) }
                            }
                            .font(.caption)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { RecordContextMenu(record: h) }
    }
}

// MARK: - Course

/// A course as a curriculum map: each chapter with the theories and concepts it teaches,
/// beside its study units and sources.
struct CourseWorkspace: View {
    @Environment(AppModel.self) private var model
    let course: Record
    @State private var showDetails = false
    @State private var showTheorySheet = false

    var body: some View {
        let connections = model.connections(course.id)
        let taught = connections.filter { $0.outgoing && $0.link.relation == .informs }
        let chapters = Dictionary(grouping: taught) { Self.chapter($0.link.locator) }
            .sorted { Self.chapterOrder($0.key) < Self.chapterOrder($1.key) }
        let parts = connections.filter { !$0.outgoing && $0.link.relation == .partOf }.map(\.other)
        let partOf = connections.filter { $0.outgoing && $0.link.relation == .partOf }.map(\.other)
        let taughtIDs = Set(taught.map(\.other.id))
        let rest = connections.filter { !taughtIDs.contains($0.other.id) && $0.link.relation != .partOf }.map(\.other)

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                WorldHeader(record: course, summary: course.plainExcerpt)
                if !partOf.isEmpty {
                    HStack(spacing: 6) {
                        Text("Part of").foregroundStyle(.secondary)
                        ForEach(partOf) { p in Button(p.displayTitle) { model.enter(p.id) }.buttonStyle(.link) }
                    }
                    .font(.callout)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 6)
            Board {
                if !parts.isEmpty {
                    BoardColumn(title: parts.allSatisfy { $0.kind == .course } ? "Courses" : "Study units", count: parts.count,
                                tint: Theme.areaColor(.education)) {
                        ForEach(parts.sorted { $0.displayTitle < $1.displayTitle }) { RecordCard(record: $0, subtitle: $0.status, titleSize: 13.5) }
                    }
                }
                ForEach(chapters, id: \.key) { chapter, items in
                    BoardColumn(title: chapter, count: items.count, tint: Theme.areaColor(.atlas), width: 250) {
                        ForEach(items.sorted { $0.other.displayTitle < $1.other.displayTitle }) { c in
                            RecordCard(record: c.other, subtitle: c.link.locator == chapter ? nil : c.link.locator, titleSize: 13.5)
                        }
                    }
                }
                if !rest.isEmpty {
                    BoardColumn(title: "Also connected", count: rest.count, tint: .secondary) {
                        ForEach(rest) { RecordCard(record: $0, titleSize: 13.5) }
                    }
                }
                if taught.isEmpty && parts.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("No theories connected yet.").font(Theme.serif(17))
                        Text("While you study a chapter, add the theory you meet and link it to your research in one step.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("New Theory from This Course…") { showTheorySheet = true }
                    }
                    .frame(width: 320, alignment: .leading)
                    .padding(16)
                }
            }
        }
        .detailsPanel(isPresented: showDetails) { RecordEditor(record: course, model: model).id(course.id) }
        .sheet(isPresented: $showTheorySheet) { TheoryFromStudySheet(origin: course) }
        .toolbar {
            ToolbarItemGroup {
                Button { showTheorySheet = true } label: { Label("New Theory", systemImage: "plus") }
                    .help("Capture a theory met in this course and connect it to a dossier")
                Button { showDetails.toggle() } label: { Label("Details", systemImage: "sidebar.trailing") }
                    .help("Edit the course itself")
            }
        }
        .navigationTitle(course.displayTitle)
    }

    /// "Course reader H6 §6.2.2" → "Chapter 6"; anything without a chapter number keeps its text.
    static func chapter(_ locator: String) -> String {
        let trimmed = locator.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "No chapter given" }
        if let r = trimmed.range(of: #"\b(H|Ch\.?|Chapter|Hoofdstuk)\s?\d+"#, options: [.regularExpression, .caseInsensitive]) {
            let token = trimmed[r].filter { $0.isNumber }
            return "Chapter \(token)"
        }
        return trimmed
    }

    static func chapterOrder(_ key: String) -> Int {
        if key.hasPrefix("Chapter "), let n = Int(key.dropFirst(8)) { return n }
        return key == "No chapter given" ? 10_000 : 9_000
    }
}

extension View {
    /// The record's own editor beside a board. A plain side panel rather than `.inspector`:
    /// the inspector's split view turned a long board's ideal height into a window constraint,
    /// pushing the whole window content (sidebar included) out of view.
    func detailsPanel<Panel: View>(isPresented: Bool, @ViewBuilder panel: () -> Panel) -> some View {
        HStack(spacing: 0) {
            self.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if isPresented {
                Divider()
                panel().frame(width: 440).frame(maxHeight: .infinity)
            }
        }
    }
}
