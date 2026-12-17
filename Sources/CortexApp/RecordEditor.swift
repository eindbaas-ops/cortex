import CortexDomain
import CortexStore
import CortexWriting
import SwiftUI

/// Inspector for any non-manuscript record. Every change is saved at once.
struct RecordEditor: View {
    @Environment(AppModel.self) private var model
    @State private var ctrl: DraftController
    @State private var newTag = ""
    @State private var previewBody = false
    @State private var confirmDelete = false
    @State private var showHistory = false
    @State private var showTheorySheet = false
    @State private var readerAttachment: Attachment?
    @FocusState private var titleFocused: Bool

    init(record: Record, model: AppModel) {
        _ctrl = State(initialValue: DraftController(record: record, model: model))
    }

    private var draft: Record { ctrl.draft }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ConflictBanner(controller: ctrl)
                if let error = ctrl.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
                }
                header
                properties
                if draft.kind == .dossier { DossierOverview(dossierID: draft.id) }
                if draft.kind.weighsEvidence { EvidencePanel(claim: draft) }
                if !draft.kind.fields.isEmpty || !extraFieldKeys.isEmpty { fieldsSection }
                if draft.kind == .studyUnit || draft.kind == .course { educationSection }
                if draft.kind == .source { AnnotationsSection(source: draft) }
                attachmentsSection
                connectionsSection
                notesSection
                tagsSection
                footer
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 26)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { if draft.title.isEmpty { titleFocused = true } }
        .onChange(of: model.revision) { _, _ in ctrl.reloadIfChangedElsewhere() }
        .dropDestination(for: URL.self) { urls, _ in
            for url in urls where url.isFileURL { model.perform { try model.store.addAttachment(from: url, to: draft.id) } }
            return true
        }
        .toolbar { toolbar }
        .confirmationDialog("Delete “\(draft.displayTitle)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.delete(draft.id) }
        } message: {
            Text("The record and its connections are removed. You can restore it from Review ▸ Recently Deleted.")
        }
        .sheet(isPresented: $showHistory) {
            HistorySheet(recordID: draft.id, current: draft)
        }
        .sheet(isPresented: $showTheorySheet) { TheoryFromStudySheet(origin: draft) }
        .sheet(item: $readerAttachment) { a in SourceReader(attachment: a, source: draft).frame(minWidth: 980, minHeight: 720) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            let dossiers = model.dossiers().filter { $0.id != draft.id }
            if !dossiers.isEmpty, draft.kind != .dossier {
                Menu {
                    ForEach(dossiers) { d in Button(d.displayTitle) { model.addToDossier(draft, dossier: d) } }
                } label: { Label("Add to Dossier", systemImage: "books.vertical") }
                .help("Connect this record to a research dossier")
            }
            Button { model.linkingRecordID = draft.id } label: { Label("Connect", systemImage: "link") }
                .help("Connect to another record (⌘L)")
            if draft.kind.weighsEvidence {
                Button { model.evidenceTargetID = draft.id } label: { Label("Add Evidence", systemImage: "checkmark.seal") }
            }
            Button { showHistory = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
            Button { ctrl.set(\.pinned, !draft.pinned) } label: {
                Label(draft.pinned ? "Unpin" : "Pin", systemImage: draft.pinned ? "pin.fill" : "pin")
            }
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
        }
    }

    // MARK: Header and properties

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(draft.sourceType?.title ?? draft.kind.title, systemImage: draft.sourceType?.symbol ?? draft.kind.symbol)
                    .font(.subheadline).foregroundStyle(.secondary)
                if let e = draft.epistemic { EpistemicBadge(epistemic: e) }
                VerificationBadge(record: draft)
            }
            TextField("Title", text: ctrl.binding(\.title), axis: .vertical)
                .font(Theme.serif(27, .semibold))
                .textFieldStyle(.plain)
                .focused($titleFocused)
        }
    }

    private var properties: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                label("Kind")
                KindMenu(kind: Binding(get: { draft.kind }, set: { k in var r = draft; r.change(kind: k); ctrl.update(r) }))
                    .labelsHidden().frame(maxWidth: 280, alignment: .leading)
            }
            GridRow {
                label("Status")
                Picker("Status", selection: ctrl.binding(\.status)) {
                    ForEach(statusOptions, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 280, alignment: .leading)
            }
            GridRow {
                label("Classification")
                Picker("Classification", selection: ctrl.binding(\.epistemic)) {
                    Text("Not classified").tag(Epistemic?.none)
                    ForEach(Epistemic.allCases) { Label($0.title, systemImage: $0.symbol).tag(Epistemic?.some($0)) }
                }
                .labelsHidden().frame(maxWidth: 280, alignment: .leading)
                .help("Established theory, source material, your interpretation, hypothesis, evidence, counterevidence, conclusion or open question")
            }
            GridRow {
                label("Verification")
                Toggle(draft.kind == .source ? "Details checked against the original" : "Checked and confirmed by me",
                       isOn: ctrl.binding(\.verified))
                    .toggleStyle(.checkbox)
            }
            if draft.kind.area.isSecondary || draft.kind.area == .education {
                GridRow {
                    label("Priority")
                    Picker("Priority", selection: ctrl.binding(\.priority)) {
                        Text("None").tag(0); Text("Low").tag(1); Text("Medium").tag(2); Text("High").tag(3)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280, alignment: .leading)
                }
                GridRow {
                    label("Due")
                    HStack {
                        Toggle("", isOn: Binding(
                            get: { draft.dueDate != nil },
                            set: { ctrl.set(\.dueDate, $0 ? (draft.dueDate ?? Calendar.current.date(byAdding: .day, value: 7, to: Date())) : nil) }
                        )).labelsHidden()
                        if draft.dueDate != nil {
                            DatePicker("", selection: Binding(get: { draft.dueDate ?? Date() }, set: { ctrl.set(\.dueDate, $0) }),
                                       displayedComponents: .date).labelsHidden().fixedSize()
                        }
                    }
                }
            }
        }
    }

    private var statusOptions: [String] {
        draft.kind.statuses.contains(draft.status) ? draft.kind.statuses : [draft.status] + draft.kind.statuses
    }

    // MARK: Fields

    private var extraFieldKeys: [String] {
        let known = Set(draft.kind.fields.map(\.key))
        return draft.fields.keys.filter { !known.contains($0) && !(draft.fields[$0] ?? "").isEmpty }.sorted()
    }

    private var fieldsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(draft.kind == .source ? "Bibliographic details" : "Details",
                          trailing: draft.kind == .source ? AnyView(citationPreview) : nil)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                ForEach(draft.kind.fields, id: \.key) { spec in
                    GridRow(alignment: .firstTextBaseline) {
                        label(spec.label)
                        fieldEditor(spec)
                    }
                }
                ForEach(extraFieldKeys, id: \.self) { key in
                    GridRow(alignment: .firstTextBaseline) {
                        label(key).foregroundStyle(.tertiary)
                        TextField(key, text: ctrl.field(key), axis: .vertical).textFieldStyle(.roundedBorder)
                    }
                }
            }
        }
    }

    private var citationPreview: some View {
        Text(Bibliography.entry(for: draft).formatted)
            .font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            .frame(maxWidth: 420, alignment: .trailing)
    }

    @ViewBuilder
    private func fieldEditor(_ spec: FieldSpec) -> some View {
        switch spec.type {
        case .choice(let options):
            Picker(spec.label, selection: ctrl.field(spec.key)) {
                Text("—").tag("")
                ForEach(options, id: \.self) { o in Text(SourceType(rawValue: o)?.title ?? o).tag(o) }
            }
            .labelsHidden().frame(maxWidth: 280, alignment: .leading)
        case .longText:
            TextField(spec.label, text: ctrl.field(spec.key), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...10)
        case .url:
            HStack {
                TextField(spec.label, text: ctrl.field(spec.key)).textFieldStyle(.roundedBorder)
                if let url = URL(string: draft.fields[spec.key] ?? ""), url.scheme?.hasPrefix("http") == true {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                }
            }
        case .text:
            HStack {
                TextField(spec.label, text: ctrl.field(spec.key), axis: .vertical).textFieldStyle(.roundedBorder)
                if spec.key == "citekey" {
                    Button("Generate") {
                        let existing = Set((try? model.store.records(kind: .source))?.compactMap { $0.fields["citekey"] } ?? [])
                        ctrl.field("citekey").wrappedValue = Citekey.suggest(authors: draft.fields["authors"] ?? "",
                                                                              year: draft.fields["year"] ?? "",
                                                                              title: draft.title, existing: existing)
                    }
                    .help("Make a key from first author, year and title, e.g. coase1937nature. Cite it as [@key].")
                }
            }
        }
    }

    // MARK: Education

    private var educationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("From study to research")
            Text("Found a theory worth keeping? Record it and connect it to a dossier in one step.")
                .font(.callout).foregroundStyle(.secondary)
            Button { showTheorySheet = true } label: { Label("New Theory from This \(draft.kind.title)…", systemImage: "atom") }
        }
    }

    // MARK: Attachments

    private var attachmentsSection: some View {
        let attachments = model.attachments(draft.id)
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Files", trailing: AnyView(
                Button { model.attachFile(to: draft.id) } label: { Label("Attach…", systemImage: "paperclip") }
                    .buttonStyle(.borderless).font(.callout)
            ))
            if attachments.isEmpty {
                Text(draft.kind == .source ? "Drop the PDF here to keep it with the source; its text becomes searchable." : "Drop files here to keep them with this record.")
                    .font(.callout).foregroundStyle(.tertiary)
            }
            ForEach(attachments) { a in
                HStack {
                    Image(systemName: a.isPDF ? "doc.richtext" : a.isImage ? "photo" : "doc")
                    Text(a.filename).lineLimit(1)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(a.bytes), countStyle: .file))
                        .font(.caption).foregroundStyle(.tertiary)
                    Spacer()
                    if a.isPDF { Button("Read & Annotate") { readerAttachment = a }.buttonStyle(.borderless) }
                    Button("Open") { model.openReader(a) }.buttonStyle(.borderless)
                    Button { model.perform { try model.store.removeAttachment(a.id) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Remove file")
                }
            }
        }
    }

    // MARK: Connections

    private var connectionsSection: some View {
        let connections = model.connections(draft.id).filter { !(draft.kind.weighsEvidence && !$0.outgoing && $0.link.relation.isEvidence) }
        let groups = Dictionary(grouping: connections, by: \.label).sorted { $0.key < $1.key }
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader("Connections", trailing: AnyView(
                Button { model.linkingRecordID = draft.id } label: { Label("Connect…", systemImage: "link.badge.plus") }
                    .buttonStyle(.borderless).font(.callout)
            ))
            if connections.isEmpty {
                Text("Not connected yet. Associate it with a dossier, theory, organisation or source.")
                    .font(.callout).foregroundStyle(.tertiary)
            }
            ForEach(groups, id: \.key) { label, items in
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    ForEach(items) { c in
                        HStack(spacing: 8) {
                            Button { model.open(c.other.id) } label: {
                                Label(c.other.displayTitle, systemImage: c.other.sourceType?.symbol ?? c.other.kind.symbol)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.link)
                            Text(c.other.kind.title).font(.caption).foregroundStyle(.tertiary)
                            if !c.other.verified { Image(systemName: "exclamationmark.shield").font(.caption).foregroundStyle(.orange) }
                            Spacer()
                            Button { model.perform { try model.store.unlink(c.link.id) } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("Remove connection")
                        }
                        .padding(.leading, 8)
                    }
                }
            }
        }
    }

    // MARK: Notes

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Notes", trailing: AnyView(
                Picker("", selection: $previewBody) {
                    Text("Write").tag(false)
                    Text("Read").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 130)
            ))
            if previewBody {
                MarkdownPreview(text: draft.body)
                    .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
            } else {
                TextEditor(text: ctrl.binding(\.body))
                    .font(Theme.serif(15))
                    .lineSpacing(4)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 240)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            }
            Text("Markdown. [[Title]] links records, %% … %% keeps a note private, [@citekey] cites a source.")
                .font(.caption).foregroundStyle(.tertiary)
        }
    }

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Tags")
            FlowLayout {
                ForEach(draft.tags, id: \.self) { tag in
                    TagChip(tag: tag) { ctrl.set(\.tags, draft.tags.filter { $0 != tag }) }
                }
                TextField("Add tag", text: $newTag)
                    .textFieldStyle(.plain).frame(width: 120)
                    .onSubmit {
                        ctrl.set(\.tags, Record.normalise(tags: draft.tags + newTag.split(separator: " ").map(String.init)))
                        newTag = ""
                    }
            }
        }
    }

    private var footer: some View {
        Text("Created \(draft.createdAt.formatted(date: .abbreviated, time: .shortened)) · Updated \(draft.updatedAt.formatted(date: .abbreviated, time: .shortened)) · Version \(ctrl.version) · Origin \(draft.origin)")
            .font(.caption).foregroundStyle(.tertiary).textSelection(.enabled)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }
}

/// Lightweight Markdown rendering for notes: headings, bullets and inline styles.
struct MarkdownPreview: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(WordCount.stripPrivate(text).components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                render(line)
            }
        }
        .font(Theme.serif(15))
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func render(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("### ") {
            inline(String(trimmed.dropFirst(4))).font(Theme.serif(16, .semibold))
        } else if trimmed.hasPrefix("## ") {
            inline(String(trimmed.dropFirst(3))).font(Theme.serif(19, .semibold))
        } else if trimmed.hasPrefix("# ") {
            inline(String(trimmed.dropFirst(2))).font(Theme.serif(22, .semibold))
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•"); inline(String(trimmed.dropFirst(2))) }
                .padding(.leading, CGFloat(line.prefix { $0 == " " }.count) * 6)
        } else if trimmed.hasPrefix("> ") {
            inline(String(trimmed.dropFirst(2))).italic().foregroundStyle(.secondary).padding(.leading, 12)
        } else if trimmed.isEmpty {
            Spacer().frame(height: 4)
        } else {
            inline(line)
        }
    }

    private func inline(_ s: String) -> Text {
        let withLinks = s.replacingOccurrences(of: "[[", with: "⟦").replacingOccurrences(of: "]]", with: "⟧")
        if let attributed = try? AttributedString(markdown: withLinks, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attributed)
        }
        return Text(s)
    }
}
