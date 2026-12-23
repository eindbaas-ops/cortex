import CortexDomain
import CortexStore
import CortexWriting
import SwiftUI

// The overview of each workspace: what the window shows before you go deeper.
// Bento grids where the question is "what needs me", galleries for collections, boards for stages of work.
// Every card opens a deeper place in the same workspace; the breadcrumb leads back here.

/// A scrolling page with the standard margins.
struct OverviewPage<Content: View>: View {
    var maxWidth: CGFloat = 1280
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content() }
                .padding(.horizontal, 30)
                .padding(.vertical, 26)
                .frame(maxWidth: maxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Cards in an adaptive grid.
struct Gallery<Item: Identifiable, Card: View>: View {
    let items: [Item]
    var minWidth: CGFloat = 230
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minWidth), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
            ForEach(items) { card($0) }
        }
    }
}

struct SectionTitle: View {
    let title: String
    var count: Int? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(Theme.serif(19, .semibold))
            if let count { Text("\(count)").font(.callout).foregroundStyle(.tertiary).monospacedDigit() }
        }
    }
}

private func today() -> String { Date().formatted(.dateTime.weekday(.wide).day().month(.wide)) }

// MARK: - Research (bento)

struct ResearchHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let desk = model.perform { () -> RecordStore.Desk in _ = model.revision; return try model.store.desk() } ?? .init()
        let hypotheses = model.perform { () -> [(hypothesis: Record, balance: EvidenceBalance)] in
            _ = model.revision
            return try model.store.records(.init(kinds: [.researchHypothesis, .claim], includeDone: false)).map { h in
                (h, EvidenceBalance(try model.store.evidence(for: h.id)))
            }
        } ?? []
        let questions = model.perform { try model.store.records(.init(kinds: [.question], includeDone: false)) } ?? []
        let counter = model.perform { try model.store.records(.init(kinds: [.counterargument], includeDone: false)) } ?? []
        let unverified = model.perform { try model.store.records(.init(unverifiedOnly: true)) } ?? []

        OverviewPage {
            PageHeader(eyebrow: today(), title: "Research")
            CaptureField()
            if desk.totalRecords == 0 {
                emptyState
            } else {
                BentoLayout {
                    Tile(title: "Dossiers", symbol: RecordKind.dossier.symbol, detail: "\(desk.dossiers.count)") {
                        if desk.dossiers.isEmpty {
                            Text("No active dossier.").foregroundStyle(.secondary)
                        }
                        VStack(spacing: 10) {
                            ForEach(desk.dossiers) { d in DossierCard(dossier: d) }
                        }
                    }
                    .bentoSpan(2)

                    Tile(title: "Open questions", symbol: RecordKind.question.symbol, detail: "\(questions.count)",
                         action: { list(.kind(.question)) }) {
                        lines(questions, empty: "No open questions.")
                    }

                    Tile(title: "Hypotheses & evidence", symbol: RecordKind.researchHypothesis.symbol, detail: "\(hypotheses.count)",
                         action: { list(.kind(.researchHypothesis)) }) {
                        if hypotheses.isEmpty { Text("No hypotheses yet.").foregroundStyle(.secondary) }
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(hypotheses.prefix(6), id: \.hypothesis.id) { h in
                                VStack(alignment: .leading, spacing: 5) {
                                    RecordLine(record: h.hypothesis, trailing: h.hypothesis.status)
                                    EvidenceBar(balance: h.balance).padding(.leading, 22)
                                }
                            }
                        }
                    }
                    .bentoSpan(2)

                    Tile(title: "Counterarguments", symbol: RecordKind.counterargument.symbol, detail: "\(counter.count)",
                         action: { list(.kind(.counterargument)) }) {
                        lines(counter, empty: "None recorded. Every serious claim deserves one.")
                    }

                    Tile(title: "Manuscripts in progress", symbol: RecordKind.manuscript.symbol, detail: "\(desk.manuscripts.count)",
                         action: { model.go(to: .writing) }) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(desk.manuscripts.prefix(5)) { m in
                                RecordLine(record: m, trailing: "\(WordCount.count(m.body).formatted()) w")
                            }
                            if desk.manuscripts.isEmpty { Text("Nothing in draft.").foregroundStyle(.secondary) }
                        }
                    }

                    Tile(title: "To verify", symbol: "exclamationmark.shield", detail: "\(unverified.count)",
                         action: { model.go(to: .review); model.setPresentation(.list, for: .review); model.selection = .unverified }) {
                        Text("Sources, theories and suggestions not yet checked against the original.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        lines(Array(unverified.prefix(5)), empty: "Everything is verified.")
                    }

                    Tile(title: "Recently changed", symbol: "clock") {
                        lines(desk.recent, empty: "")
                    }
                }
            }
        }
        .navigationTitle("Research")
    }

    private func lines(_ records: [Record], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(records.prefix(6)) { RecordLine(record: $0) }
            if records.isEmpty, !empty.isEmpty { Text(empty).foregroundStyle(.secondary).font(.callout) }
            if records.count > 6 { Text("and \(records.count - 6) more").font(.caption).foregroundStyle(.tertiary) }
        }
    }

    private func list(_ scope: SidebarItem) {
        model.setPresentation(.list, for: .research)
        model.selection = scope
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("An empty desk.").font(Theme.serif(20))
            Text("Bring in your dossier and coursework, or open the example dossier to see how questions, hypotheses, theories, sources and a manuscript connect.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Example Dossier") { model.loadExampleDossier() }
                Button("Import…") { model.beginImport(.markdown) }
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
    }
}

/// A dossier as a card: its question and what it gathers so far.
struct DossierCard: View {
    @Environment(AppModel.self) private var model
    let dossier: Record

    var body: some View {
        let s = model.perform { () -> DossierSummary in _ = model.revision; return try model.store.dossierSummary(dossier.id) }
        Button { model.open(dossier.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(dossier.status).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    IntegrityMark(record: dossier)
                }
                Text(dossier.displayTitle)
                    .font(Theme.serif(18, .semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                let q = dossier.fields["question"] ?? ""
                if !q.isEmpty {
                    Text(q).font(Theme.serif(13.5)).italic().foregroundStyle(.secondary).lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                if let s {
                    HStack(spacing: 12) {
                        count(s.records(.question).count, "questions")
                        count(s.hypotheses.count, "hypotheses")
                        count(s.records(.theory).count + s.records(.framework).count, "theories")
                        count(s.records(.source).count, "sources")
                        if !s.unverified.isEmpty {
                            Label("\(s.unverified.count) unverified", systemImage: "exclamationmark.shield")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { RecordContextMenu(record: dossier) }
    }

    private func count(_ n: Int, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text("\(n)").fontWeight(.semibold).monospacedDigit()
            Text(label).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Library (gallery by shelf)

struct LibraryHome: View {
    @Environment(AppModel.self) private var model
    @State private var shelf: SourceType.Shelf?

    var body: some View {
        let sources = model.perform { () -> [Record] in _ = model.revision; return try model.store.records(kind: .source) } ?? []
        let shelves = SourceType.Shelf.allCases.compactMap { s -> (SourceType.Shelf, [Record])? in
            let items = sources.filter { r in r.sourceType.map { s.types.contains($0) } ?? false }
            return items.isEmpty ? nil : (s, items)
        }
        let shelved = Set(shelves.flatMap { $0.1.map(\.id) })
        let unshelved = sources.filter { !shelved.contains($0.id) }
        let reading = sources.filter { $0.status == "Reading" }

        OverviewPage {
            PageHeader(eyebrow: "\(sources.count) sources", title: "Library") {
                Button { model.newRecord(kind: .source) } label: { Label("New Source", systemImage: "plus") }
                Button { model.beginImport(.bibtex) } label: { Label("Import BibTeX…", systemImage: "square.and.arrow.down") }
            }
            if sources.isEmpty {
                Text("No sources yet. Add one, or import a BibTeX file from your reference manager.")
                    .foregroundStyle(.secondary)
            } else {
                shelfChips(shelves)
                if shelf == nil, !reading.isEmpty {
                    SectionTitle(title: "Reading now", count: reading.count)
                    Gallery(items: reading, minWidth: 240) { LibrarySourceCard(source: $0) }
                }
                ForEach(shelves.filter { shelf == nil || $0.0 == shelf }, id: \.0) { s, items in
                    SectionTitle(title: s.title, count: items.count)
                    Gallery(items: items.sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending },
                            minWidth: 240) { LibrarySourceCard(source: $0) }
                }
                if shelf == nil, !unshelved.isEmpty {
                    SectionTitle(title: "Other sources", count: unshelved.count)
                    Gallery(items: unshelved, minWidth: 240) { LibrarySourceCard(source: $0) }
                }
            }
        }
        .navigationTitle("Library")
    }

    private func shelfChips(_ shelves: [(SourceType.Shelf, [Record])]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("All shelves", selected: shelf == nil) { shelf = nil }
                ForEach(shelves, id: \.0) { s, items in
                    chip("\(s.title)  \(items.count)", selected: shelf == s) { shelf = s }
                }
            }
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(selected ? Theme.accent.opacity(0.18) : Color.primary.opacity(0.05), in: Capsule())
                .foregroundStyle(selected ? Theme.accent : .primary)
        }
        .buttonStyle(.plain)
    }
}

/// A source as a card: type, title, authors and year, reading state, and whether a document is attached.
struct LibrarySourceCard: View {
    @Environment(AppModel.self) private var model
    let source: Record

    var body: some View {
        let files = model.attachments(source.id)
        Button { model.open(source.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: source.sourceType?.symbol ?? "doc.text").foregroundStyle(Theme.areaColor(.library))
                    Text(source.sourceType?.title ?? "Source")
                    Spacer()
                    if !files.isEmpty { Image(systemName: "paperclip").help("\(files.count) attached document(s)") }
                    IntegrityMark(record: source)
                }
                .font(.caption).foregroundStyle(.secondary)
                Text(source.displayTitle)
                    .font(Theme.serif(14.5, .semibold))
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !source.sourceByline.isEmpty {
                    Text(source.sourceByline).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack {
                    Text(source.status).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    Spacer()
                    if let pdf = files.first {
                        Button("Read") { model.openReader(pdf) }
                            .buttonStyle(.borderless).font(.caption)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { RecordContextMenu(record: source) }
    }
}

// MARK: - Education (course gallery)

struct EducationHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let all = model.perform { () -> [Record] in
            _ = model.revision
            return try model.store.records(.init(kinds: [.course, .studyUnit, .certification, .competency]))
        } ?? []
        let courses = all.filter { $0.kind == .course }
        let programmes = courses.filter { c in model.connections(c.id).contains { !$0.outgoing && $0.link.relation == .partOf && $0.other.kind == .course } }
        let single = courses.filter { c in !programmes.contains { $0.id == c.id } }
        let groups: [(String, [Record])] = [
            ("In progress", single.filter { $0.status == "In progress" }),
            ("Planned", single.filter { $0.status == "Planned" }),
            ("Completed", single.filter { $0.status == "Completed" }),
            ("Dropped", single.filter { $0.status == "Dropped" }),
        ].filter { !$0.1.isEmpty }

        OverviewPage {
            PageHeader(eyebrow: "Courses, certifications and competencies", title: "Education") {
                Button { model.newRecord(kind: .course) } label: { Label("New Course", systemImage: "plus") }
            }
            if all.isEmpty {
                Text("No courses yet. Add the course you are studying; every theory you meet in it can link straight to your research.")
                    .foregroundStyle(.secondary)
            }
            if !programmes.isEmpty {
                SectionTitle(title: "Programmes", count: programmes.count)
                Gallery(items: programmes, minWidth: 320) { CourseCard(course: $0, large: true) }
            }
            ForEach(groups, id: \.0) { title, items in
                SectionTitle(title: title, count: items.count)
                Gallery(items: items, minWidth: 250) { CourseCard(course: $0) }
            }
            let other = all.filter { $0.kind != .course }
            if !other.isEmpty {
                SectionTitle(title: "Study units, certifications & competencies", count: other.count)
                Gallery(items: other, minWidth: 230) { RecordCard(record: $0, subtitle: $0.status, titleSize: 13.5) }
            }
        }
        .navigationTitle("Education")
    }
}

/// A course with how much of it already feeds your research.
struct CourseCard: View {
    @Environment(AppModel.self) private var model
    let course: Record
    var large = false

    var body: some View {
        let c = model.connections(course.id)
        let taught = c.filter { $0.outgoing && $0.link.relation == .informs }
        let parts = c.filter { !$0.outgoing && $0.link.relation == .partOf }
        Button { model.open(course.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: RecordKind.course.symbol).foregroundStyle(Theme.areaColor(.education))
                    Text(parts.isEmpty ? course.status : "Programme · \(course.status)")
                    Spacer()
                    IntegrityMark(record: course)
                }
                .font(.caption).foregroundStyle(.secondary)
                Text(course.displayTitle)
                    .font(Theme.serif(large ? 18 : 15, .semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let code = course.fields["code"], !code.isEmpty {
                    Text(code).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    if !parts.isEmpty { Label("\(parts.count) courses", systemImage: "square.stack") }
                    Label("\(taught.count) theories", systemImage: RecordKind.theory.symbol)
                    let research = taught.filter { t in model.connections(t.other.id).contains { [.research, .writing].contains($0.other.kind.area) } }
                    if !research.isEmpty { Label("\(research.count) in research", systemImage: "arrow.triangle.branch") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: large ? 130 : 120, alignment: .topLeading)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { RecordContextMenu(record: course) }
    }
}

// MARK: - Writing (manuscript gallery)

struct WritingHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let manuscripts = model.perform { () -> [Record] in _ = model.revision; return try model.store.records(kind: .manuscript) } ?? []
        let active = manuscripts.filter { $0.status != Workflow.published }.sorted { $0.updatedAt > $1.updatedAt }
        let published = manuscripts.filter { $0.status == Workflow.published }

        OverviewPage {
            PageHeader(eyebrow: "\(manuscripts.count) manuscripts", title: "Writing") {
                Button { model.newManuscript() } label: { Label("New Manuscript", systemImage: "square.and.pencil") }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            if manuscripts.isEmpty {
                Button { model.newManuscript() } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "square.and.pencil").font(.title2)
                        Text("Begin a manuscript").font(Theme.serif(17, .semibold))
                        Text("An article, a chapter or a thesis. Sources and evidence stay one click away while you write.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(18).frame(maxWidth: 380, alignment: .leading)
                }
                .buttonStyle(CardButtonStyle())
            }
            if !active.isEmpty {
                SectionTitle(title: "On the desk", count: active.count)
                Gallery(items: active, minWidth: 300) { ManuscriptCard(manuscript: $0) }
            }
            if !published.isEmpty {
                SectionTitle(title: "Published", count: published.count)
                Gallery(items: published, minWidth: 300) { ManuscriptCard(manuscript: $0) }
            }
        }
        .navigationTitle("Writing")
    }
}

/// A manuscript as a page: title, opening lines, length and stage.
struct ManuscriptCard: View {
    @Environment(AppModel.self) private var model
    let manuscript: Record
    var compact = false

    var body: some View {
        Button { model.open(manuscript.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(manuscript.status.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.7)
                        .foregroundStyle(Self.tint(manuscript.status))
                    Spacer()
                    if let c = manuscript.fields["collection"], !c.isEmpty { Text(c).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Text(manuscript.displayTitle)
                    .font(Theme.serif(compact ? 15 : 19, .semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                let abstract = manuscript.fields["abstract"].flatMap { $0.isEmpty ? nil : $0 } ?? manuscript.plainExcerpt
                if !abstract.isEmpty {
                    Text(abstract)
                        .font(Theme.serif(compact ? 12 : 13.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(compact ? 3 : 5)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                HStack {
                    Text("\(WordCount.count(manuscript.body).formatted()) words")
                    Spacer()
                    Text(manuscript.updatedAt.formatted(.relative(presentation: .named)))
                }
                .font(.caption).foregroundStyle(.tertiary)
            }
            .padding(compact ? 12 : 16)
            .frame(maxWidth: .infinity, minHeight: compact ? 0 : 190, alignment: .topLeading)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { RecordContextMenu(record: manuscript) }
    }

    static func tint(_ status: String) -> Color {
        switch status {
        case Workflow.review: .orange
        case Workflow.approved: .blue
        case Workflow.published: Theme.supports
        case Workflow.revised: .purple
        default: .secondary
        }
    }
}

// MARK: - Publications (editorial board)

struct PublicationsHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let manuscripts = model.perform { () -> [Record] in _ = model.revision; return try model.store.records(kind: .manuscript) } ?? []
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(eyebrow: "Draft → Review → Approved → Published → Revised", title: "Publications") {
                Button { model.showPublishingSettings = true } label: { Label("Publishing Settings", systemImage: "gearshape") }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            Text("Only an approved revision can be sent, and only after you see exactly what goes out.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 24).padding(.top, 4)
            Board {
                ForEach(Workflow.statuses, id: \.self) { status in
                    let items = manuscripts.filter { $0.status == status }.sorted { $0.updatedAt > $1.updatedAt }
                    BoardColumn(title: status, count: items.count, tint: ManuscriptCard.tint(status), width: 280) {
                        ForEach(items) { ManuscriptCard(manuscript: $0, compact: true) }
                        if items.isEmpty {
                            Text(Self.hint(status)).font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 6)
                        }
                    }
                }
            }
        }
        .navigationTitle("Publications")
    }

    static func hint(_ status: String) -> String {
        switch status {
        case Workflow.draft: "New manuscripts start here."
        case Workflow.review: "Set a draft to Review when it is ready to be read critically."
        case Workflow.approved: "Approve from the manuscript's publication panel; that freezes the revision."
        case Workflow.published: "Published after you confirm the exact payload."
        default: "A published article you are changing again."
        }
    }
}

// MARK: - Radars (ranked intelligence cards)

/// A record from the strategy and venture areas, ranked by what deserves attention now.
struct RadarItem: Identifiable {
    let record: Record
    let score: Int
    let reasons: [String]
    var id: RecordID { record.id }

    init(_ r: Record, now: Date = Date()) {
        var score = r.priority * 3
        var reasons: [String] = []
        if r.priority > 0 { reasons.append(r.priority >= 3 ? "High priority" : "Priority \(r.priority)") }
        if let due = r.dueDate, !r.isDone {
            let days = Calendar.current.dateComponents([.day], from: now, to: due).day ?? 0
            if days < 0 { score += 8; reasons.append("Overdue \(-days)d") }
            else if days <= 7 { score += 6; reasons.append("Due in \(days)d") }
            else if days <= 30 { score += 3; reasons.append("Due in \(days)d") }
        }
        let actionable: Set<String> = ["Next", "Pursuing", "Qualifying", "Bid / no-bid", "Preparing", "Running", "Testing", "Validating", "Active", "Open"]
        if actionable.contains(r.status) { score += 4; reasons.append(r.status) }
        if now.timeIntervalSince(r.updatedAt) < 7 * 86_400 { score += 1; reasons.append("Recently touched") }
        if r.isDone { score -= 20 }
        self.record = r
        self.score = score
        self.reasons = reasons
    }
}

struct RadarsHome: View {
    @Environment(AppModel.self) private var model
    @State private var area: Area?

    var body: some View {
        let all = model.perform { () -> [Record] in
            _ = model.revision
            return try model.store.records(.init(kinds: Area.secondary.flatMap(\.kinds), includeDone: false))
        } ?? []
        let ranked = all.filter { area == nil || $0.kind.area == area }.map { RadarItem($0) }.sorted { $0.score > $1.score }
        let top = Array(ranked.prefix(6))
        let rest = Array(ranked.dropFirst(6))

        OverviewPage {
            PageHeader(eyebrow: "Strategy, opportunities, ventures and market knowledge", title: "Radars") {
                Button { WebComposer.shared.open(store: model.store, context: [("view", "hub")]) } label: { Label("Open News Hub", systemImage: "newspaper") }
                Button { model.newRecord(kind: .opportunity) } label: { Label("New Opportunity", systemImage: "plus") }
            }
            Picker("Area", selection: $area) {
                Text("All").tag(Area?.none)
                ForEach(Area.secondary) { a in Text(a.title).tag(Area?.some(a)) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 520)
            if ranked.isEmpty {
                Text("Nothing on the radar. Objectives, opportunities, tenders and ventures appear here, ranked by urgency and priority.")
                    .foregroundStyle(.secondary)
            } else {
                SectionTitle(title: "Needs attention")
                Gallery(items: top, minWidth: 300) { RadarCard(item: $0, prominent: true) }
                if !rest.isEmpty {
                    SectionTitle(title: "On the radar", count: rest.count)
                    Gallery(items: rest, minWidth: 240) { RadarCard(item: $0, prominent: false) }
                }
            }
        }
        .navigationTitle("Radars")
    }
}

struct RadarCard: View {
    @Environment(AppModel.self) private var model
    let item: RadarItem
    let prominent: Bool

    var body: some View {
        let r = item.record
        Button { model.open(r.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: r.kind.symbol).foregroundStyle(Theme.areaColor(r.kind.area))
                    Text(r.kind.title)
                    Spacer()
                    if let due = r.dueDate { DueLabel(date: due, done: r.isDone) }
                }
                .font(.caption).foregroundStyle(.secondary)
                Text(r.displayTitle)
                    .font(Theme.serif(prominent ? 16.5 : 14, .semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if prominent, !r.plainExcerpt.isEmpty {
                    Text(r.plainExcerpt).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                if !item.reasons.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(item.reasons.prefix(3), id: \.self) { reason in
                            Text(reason).font(.caption2)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                }
            }
            .padding(prominent ? 14 : 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { RecordContextMenu(record: r) }
    }
}

// MARK: - Inbox (triage cards)

struct InboxHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.perform { () -> [Record] in
            _ = model.revision
            return try model.store.records(.init(kinds: Area.inbox.kinds, includeDone: false))
        }?.filter { $0.status != "Processed" && $0.status != "Archived" } ?? []

        OverviewPage(maxWidth: 1100) {
            PageHeader(eyebrow: items.isEmpty ? "Nothing waiting" : "\(items.count) to process", title: "Inbox")
            CaptureField(prompt: "Capture now, sort later…   quote: · source: · theory: · hyp:  #tag")
            if items.isEmpty {
                Text("Captured ideas, quotations, links and excerpts land here until you classify them or file them in a dossier.")
                    .foregroundStyle(.secondary)
            }
            Gallery(items: items, minWidth: 300) { InboxCard(record: $0) }
        }
        .navigationTitle("Inbox")
    }
}

/// A captured item with the three decisions that process it.
struct InboxCard: View {
    @Environment(AppModel.self) private var model
    let record: Record

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.open(record.id) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: record.kind.symbol).foregroundStyle(Theme.areaColor(.inbox))
                        Text(record.kind.title)
                        Spacer()
                        Text(record.createdAt.formatted(.relative(presentation: .named)))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Text(record.displayTitle)
                        .font(Theme.serif(15, .semibold))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !record.plainExcerpt.isEmpty {
                        Text(record.plainExcerpt).font(Theme.serif(13)).foregroundStyle(.secondary).lineLimit(4)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
            HStack(spacing: 4) {
                Menu("Classify") {
                    ForEach(Area.primary) { area in
                        Section(area.title) {
                            ForEach(area.kinds.filter { $0 != .manuscript }) { k in Button(k.title) { model.change(record, to: k) } }
                        }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize()
                let dossiers = model.dossiers()
                if !dossiers.isEmpty {
                    Menu("File in Dossier") {
                        ForEach(dossiers) { d in Button(d.displayTitle) { model.addToDossier(record, dossier: d) } }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                Spacer()
                Button("Processed") { model.setStatus(record, "Processed") }
                    .buttonStyle(.borderless)
                    .disabled(!record.kind.statuses.contains("Processed"))
            }
            .font(.callout)
        }
        .padding(12)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .contextMenu { RecordContextMenu(record: record) }
    }
}

// MARK: - Review (integrity board)

struct ReviewHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let proposals = model.perform { () -> [Proposal] in _ = model.revision; return try model.store.proposals(status: .pending) } ?? []
        let unverified = model.perform { try model.store.records(.init(unverifiedOnly: true)) } ?? []
        let unconnected = model.perform { try model.store.unconnected(limit: 200) } ?? []
        let duplicates = model.perform { try model.store.duplicateCandidates() } ?? []

        VStack(alignment: .leading, spacing: 0) {
            PageHeader(eyebrow: "Nothing changes until you decide", title: "Review")
                .padding(.horizontal, 24).padding(.top, 22)
            Board {
                BoardColumn(title: "Agent proposals", count: proposals.count, tint: .purple, width: 300) {
                    ForEach(proposals) { p in
                        Button { openProposal(p.id) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Image(systemName: "sparkles").foregroundStyle(.purple)
                                    Text(p.action.title)
                                    Spacer()
                                    Text(p.agent).foregroundStyle(.tertiary)
                                }
                                .font(.caption).foregroundStyle(.secondary)
                                Text(p.payload.title ?? model.record(p.targetID ?? p.payload.to)?.displayTitle ?? "Proposal")
                                    .font(Theme.serif(14, .semibold)).multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !p.rationale.isEmpty {
                                    Text(p.rationale).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(CardButtonStyle())
                    }
                    if proposals.isEmpty {
                        Text("No proposals waiting. Agents propose with `cortex propose`.").font(.caption).foregroundStyle(.tertiary)
                            .padding(.horizontal, 6)
                    }
                }
                BoardColumn(title: "To verify", count: unverified.count, tint: .orange) {
                    ForEach(unverified.prefix(80)) { RecordCard(record: $0, subtitle: $0.kind == .source ? $0.sourceByline : nil, titleSize: 13.5) }
                }
                BoardColumn(title: "Possible duplicates", count: duplicates.count, tint: .yellow) {
                    ForEach(Array(duplicates.prefix(40).enumerated()), id: \.offset) { _, d in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(d.reason).font(.caption).foregroundStyle(.secondary)
                            RecordLine(record: d.a)
                            RecordLine(record: d.b)
                        }
                        .padding(12)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline, lineWidth: 0.5))
                    }
                }
                BoardColumn(title: "Unconnected", count: unconnected.count, tint: .secondary) {
                    ForEach(unconnected.prefix(80)) { RecordCard(record: $0, titleSize: 13.5) }
                }
            }
        }
        .toolbar {
            Button { model.setPresentation(.list, for: .review); model.selection = .deleted } label: {
                Label("Recently Deleted", systemImage: "trash")
            }
            .help("Restore deleted records")
        }
        .navigationTitle("Review")
    }

    private func openProposal(_ id: String) {
        model.setPresentation(.list, for: .review)
        model.selection = .proposals
        model.selectedProposalID = id
    }
}
